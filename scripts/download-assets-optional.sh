#!/usr/bin/env bash
set -euo pipefail

# download-assets-optional.sh
#
# Non-interactive:
#   download-assets-optional.sh model-list-qwen.txt [/opt/runpod-slim/ComfyUI/models]
#     -> reads /workspace/runpod-slim/asset-lists/model-list-qwen.txt
#
# Interactive (no args):
#   download-assets-optional.sh
#     -> menu from:
#          /workspace/runpod-slim/asset-lists/model-list-optional.txt
#          /workspace/runpod-slim/asset-lists/lora-list-optional.txt
#        and downloads the selected single item
#
# Line formats:
# HF:
#   hf  owner/repo  local_name  local_subfolder  path_in_repo
# CV:
#   cv  name        local_name  local_subfolder  modelId  fileId

ASSET_LISTS_DIR="/workspace/runpod-slim/asset-lists"
OPTIONAL_MODEL_LIST="${ASSET_LISTS_DIR}/model-list-optional.txt"
OPTIONAL_LORA_LIST="${ASSET_LISTS_DIR}/lora-list-optional.txt"

LIST_NAME="${1:-}"
MODELS_ROOT="${2:-/opt/runpod-slim/ComfyUI/models}"

mkdir -p "$MODELS_ROOT"

if [[ -n "$LIST_NAME" ]]; then
  LIST_FILE="${ASSET_LISTS_DIR}/${LIST_NAME}"
  [[ -f "$LIST_FILE" ]] || { echo "[dl] List file not found: $LIST_FILE" >&2; exit 0; }
  [[ -s "$LIST_FILE" ]] || { echo "[dl] List file empty: $LIST_FILE" >&2; exit 0; }

  echo "[dl] Using list: $LIST_FILE"
  echo "[dl] Models root: $MODELS_ROOT"

  python3 - "$LIST_FILE" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, subprocess, time, math
from urllib.parse import quote

list_file = sys.argv[1]
models_root = sys.argv[2]

DEFAULT_EST_BPS = int(os.environ.get("DL_EST_BPS", "80000000"))
last_speed_bps = None

def fmt_bytes(n):
    if n is None: return "unknown"
    n = float(n)
    for unit in ["B","KiB","MiB","GiB","TiB"]:
        if n < 1024 or unit == "TiB":
            return f"{n:.1f}{unit}" if unit != "B" else f"{int(n)}B"
        n /= 1024

def fmt_eta(seconds):
    if seconds is None or seconds == math.inf: return "unknown"
    seconds = int(max(0, seconds))
    m, s = divmod(seconds, 60)
    h, m = divmod(m, 60)
    if h: return f"{h}h{m:02d}m"
    if m: return f"{m}m{s:02d}s"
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

    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error",
           "--write-out", " done_http=%{http_code} bytes=%{size_download} time=%{time_total}s speed=%{speed_download}B/s\n",
           "-o", tmp_path] + headers + [url]

    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    while True:
        ret = p.poll()
        if ret is not None:
            break
        try:
            cur = os.path.getsize(tmp_path)
            print(f"[dl] progress: {os.path.basename(dest_path)} {fmt_bytes(cur)}/{fmt_bytes(size_bytes)}")
        except FileNotFoundError:
            pass
        time.sleep(5)

    out, err = p.communicate()
    if out.strip():
        print(out, end="")
    if err.strip():
        print(err, end="", file=sys.stderr)

    if ret != 0:
        print(f"[dl] ERROR: {tag}: curl exit={ret}", file=sys.stderr)
        try: os.remove(tmp_path)
        except FileNotFoundError: pass
        return False

    os.replace(tmp_path, dest_path)
    last_speed_bps = os.path.getsize(dest_path) / max(0.001, (time.time() - t0))
    return True

def iter_entries(path):
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            hash_pos = line.find(" #")
            if hash_pos != -1:
                line = line[:hash_pos].rstrip()
                if not line:
                    continue
            parts = shlex.split(line)
            yield parts, raw

ok = True
for parts, raw in iter_entries(list_file):
    src = parts[0].lower()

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
        if len(parts) < 6:
            print(f"[dl] Skipping CV line (need: cv name local_name local_subfolder modelId fileId): {raw!r}", file=sys.stderr)
            ok = False
            continue
        local_name = parts[2]
        subfolder  = parts[3]
        model_id   = parts[4]
        file_id    = parts[5]
        url = f"https://civitai.red/api/download/models/{model_id}?fileId={file_id}"
        api_key = os.environ.get("CIVITAI_API_KEY")
        headers = ["-H", f"Authorization: Bearer {api_key}"] if api_key else []
        tag = f"civitai model={model_id} file={file_id}"
    else:
        print(f"[dl] Skipping unknown source: {raw!r}", file=sys.stderr)
        ok = False
        continue

    out_dir = os.path.join(models_root, subfolder)
    os.makedirs(out_dir, exist_ok=True)
    out_path = os.path.join(out_dir, local_name)

    if os.path.exists(out_path):
        print(f"[dl] Exists, skipping: {out_path}")
        continue

    if not curl_download(url, headers, out_path, tag):
        ok = False

print("[dl] Done.")
raise SystemExit(0 if ok else 1)
PY

  exit $?
fi

# ---------------- interactive mode ----------------
echo "[dl] No list argument provided."
echo "[dl] Interactive mode: choose ONE item to download from optional lists."
echo

python3 - "$OPTIONAL_MODEL_LIST" "$OPTIONAL_LORA_LIST" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, subprocess, time, math
from urllib.parse import quote

opt_model = sys.argv[1]
opt_lora  = sys.argv[2]
models_root = sys.argv[3]

DEFAULT_EST_BPS = int(os.environ.get("DL_EST_BPS", "80000000"))
last_speed_bps = None

def fmt_bytes(n):
    if n is None: return "unknown"
    n = float(n)
    for unit in ["B","KiB","MiB","GiB","TiB"]:
        if n < 1024 or unit == "TiB":
            return f"{n:.1f}{unit}" if unit != "B" else f"{int(n)}B"
        n /= 1024

def fmt_eta(seconds):
    if seconds is None or seconds == math.inf: return "unknown"
    seconds = int(max(0, seconds))
    m, s = divmod(seconds, 60)
    h, m = divmod(m, 60)
    if h: return f"{h}h{m:02d}m"
    if m: return f"{m}m{s:02d}s"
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

    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error",
           "--write-out", " done_http=%{http_code} bytes=%{size_download} time=%{time_total}s speed=%{speed_download}B/s\n",
           "-o", tmp_path] + headers + [url]

    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    while True:
        ret = p.poll()
        if ret is not None:
            break
        try:
            cur = os.path.getsize(tmp_path)
            print(f"[dl] progress: {
