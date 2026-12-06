#!/usr/bin/env bash
set -euo pipefail

# download-assets.sh

# Usage: download-assets.sh /path/to/list.txt [/opt/runpod-slim/ComfyUI/models]
# Supports per-line sources:
# Hugging Face:
#   hf  owner/repo  local_name local_subfolder  path_in_repo
# Civitai:
#   cv name local_name local_subfolder modelId  fileId  

# Notes:
# - HF auth uses HF_TOKEN if set (works for gated/private models).
# - Civitai auth uses CIVITAI_API_KEY if set, sent as Authorization: Bearer ...
# - Uses HEAD to estimate size (best-effort) + ETA using last observed speed.
# - Downloads to .part then atomic rename.
# - Skips files that already exist.


ASSET_LISTS_DIR="/workspace/runpod-slim/asset-lists"

LIST_NAME="${1:?missing list filename (e.g. model-list-optional.txt)}"
LIST_FILE="${ASSET_LISTS_DIR}/${LIST_NAME}"

MODELS_ROOT="${2:-/opt/runpod-slim/ComfyUI/models}"

if [[ ! -f "$LIST_FILE" ]]; then
  echo "[dl] List file not found: $LIST_FILE (nothing to download, exiting)"
  exit 0
fi

if [[ ! -s "$LIST_FILE" ]]; then
  echo "[dl] List file empty: $LIST_FILE (nothing to download, exiting)"
  exit 0
fi

mkdir -p "$MODELS_ROOT"

echo "[dl] Using list: $LIST_FILE"
echo "[dl] Models root: $MODELS_ROOT"

if python3 - "$LIST_FILE" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, subprocess, time, math
from urllib.parse import quote

list_file = sys.argv[1]
models_root = sys.argv[2]

DEFAULT_EST_BPS = int(os.environ.get("DL_EST_BPS", "80000000"))  # bytes/sec
last_speed_bps = None
seen = 0   # usable entries (non-comment, non-blank)

def fmt_bytes(n):
    if n is None:
        return "unknown"
    n = float(n)
    for unit in ["B","KiB","MiB","GiB","TiB"]:
        if n < 1024 or unit == "TiB":
            return f"{n:.1f}{unit}" if unit != "B" else f"{int(n)}B"
        n /= 1024

def fmt_eta(seconds):
    if seconds is None or seconds == math.inf:
        return "unknown"
    seconds = int(max(0, seconds))
    m, s = divmod(seconds, 60)
    h, m = divmod(m, 60)
    if h:
        return f"{h}h{m:02d}m"
    if m:
        return f"{m}m{s:02d}s"
    return f"{s}s"

def head_content_length(url, headers):
    cmd = ["curl", "-sSIL", "-L"] + headers + [url]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        return None

    cl = None
    for line in r.stdout.splitlines():
        if line.lower().startswith("content-length:"):
            try:
                cl = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
    return cl


def curl_download(url, headers, dest_path, tag):
    global last_speed_bps

    size_bytes = head_content_length(url, headers)
    est_bps = last_speed_bps or DEFAULT_EST_BPS
    est_eta = (size_bytes / est_bps) if (size_bytes and est_bps > 0) else None

    print(f"[dl] {tag} -> {dest_path}")
    print(f"[dl] size={fmt_bytes(size_bytes)} est_speed={fmt_bytes(est_bps)}/s est_time={fmt_eta(est_eta)}")

    tmp_path = dest_path + ".part"
    t0 = time.time()

    # Run curl quietly
    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error",
           "--write-out", " done_http=%{http_code} bytes=%{size_download} time=%{time_total}s speed=%{speed_download}B/s\n",
           "-o", tmp_path] + headers + [url]

    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    # Progress tick every 5s: print current downloaded size from the .part file
    while True:
        ret = p.poll()
        if ret is not None:
            break
        try:
            cur = os.path.getsize(tmp_path)
            print(f"[dl] progress: {os.path.basename(dest_path)} {fmt_bytes(cur)}/{fmt_bytes(size_bytes)}")
        except FileNotFoundError:
            # curl may not have created the file yet
            pass
        time.sleep(5)

    out, err = p.communicate()
    if out.strip():
        # includes the --write-out line
        print(out, end="")
    if err.strip():
        # should be empty unless curl errors
        print(err, end="", file=sys.stderr)

    if ret != 0:
        print(f"[dl] ERROR: {tag}: curl exit={ret}", file=sys.stderr)
        try: os.remove(tmp_path)
        except FileNotFoundError: pass
        return False

    os.replace(tmp_path, dest_path)

    dt = max(0.001, time.time() - t0)
    last_speed_bps = os.path.getsize(dest_path) / dt
    return True


def iter_entries(path):
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            # allow inline comments starting with ' #'
            hash_pos = line.find(" #")
            if hash_pos != -1:
                line = line[:hash_pos].rstrip()
                if not line:
                    continue
            try:
                parts = shlex.split(line)
            except ValueError:
                print(f"[dl] Skipping unparsable line: {raw!r}", file=sys.stderr)
                continue
            yield parts, raw

ok = True
os.makedirs(models_root, exist_ok=True)

for parts, raw in iter_entries(list_file):
    if not parts:
        continue

    src = parts[0].lower()
    seen += 1

    if src == "hf":
        if len(parts) < 5:
            print(f"[dl] Skipping HF line (need: hf repo local_name local_subfolder repo_path): {raw!r}", file=sys.stderr)
            ok = False
            continue

        repo_id    = parts[1]
        local_name = parts[2] 
        subfolder  = parts[3]
        repo_path  = parts[4]        

        url = f"https://huggingface.co/{repo_id}/resolve/main/{quote(repo_path)}"
        hf_token = os.environ.get("HF_TOKEN")
        headers = ["-H", f"Authorization: Bearer {hf_token}"] if hf_token else []
        tag = f"hf {repo_id}:{repo_path}"

    elif src == "cv":
        # civitai modelId fileId subfolder [local_name]
        if len(parts) < 6:
            print(f"[dl] Skipping Civitai line (need: cv name local_name local_subfolder modelId fileId): {raw!r}", file=sys.stderr)
            ok = False
            continue
            
        name_null  = parts[1]
        local_name = parts[2]
        subfolder  = parts[3]
        model_id   = parts[4]
        file_id    = parts[5]          

        url = f"https://civitai.red/api/download/models/{model_id}?fileId={file_id}"
        api_key = os.environ.get("CIVITAI_API_KEY")
        headers = ["-H", f"Authorization: Bearer {api_key}"] if api_key else []
        tag = f"civitai model={model_id} file={file_id}"

    else:
        print(f"[dl] Skipping line with unknown source '{src}': {raw!r}", file=sys.stderr)
        ok = False
        continue

    target_dir = os.path.join(models_root, subfolder)
    os.makedirs(target_dir, exist_ok=True)
    out_path = os.path.join(target_dir, local_name)

    if os.path.exists(out_path):
        print(f"[dl] Exists, skipping: {out_path}")
        continue

    if not curl_download(url, headers, out_path, tag):
        ok = False

if seen == 0:
    print("[dl] No usable entries (file may be comments-only).")
    raise SystemExit(0)

print("[dl] Done.")
raise SystemExit(0 if ok else 1)
PY
then
  echo "###### Download Successful #######"
else
  echo "###### Download Complete - Errors identified ######"
fi
