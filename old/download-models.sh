#!/usr/bin/env bash
set -euo pipefail

# Defaults: list file and ComfyUI models root
LIST_FILE="${1:-/workspace/runpod-slim/model-list.txt}"
MODELS_ROOT="${2:-/opt/runpod-slim/ComfyUI/models}"

if [[ ! -f "$LIST_FILE" ]]; then
  echo "[model-dl] List file not found: $LIST_FILE (nothing to download, exiting)"
  exit 0
fi

mkdir -p "$MODELS_ROOT"

if [[ -z "${HF_TOKEN:-}" ]]; then
  echo "[model-dl] WARNING: HF_TOKEN not set; private/gated models may 404." >&2
fi

echo "[model-dl] Using list: $LIST_FILE"
echo "[model-dl] Models root: $MODELS_ROOT"

if python3 - "$LIST_FILE" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, subprocess, time, math
from urllib.parse import quote

list_file = sys.argv[1]
models_root = sys.argv[2]

# First-file estimate (bytes/sec) if we have no history yet.
DEFAULT_EST_BPS = int(os.environ.get("DL_EST_BPS", "80000000"))  # ~76 MiB/s
last_speed_bps = None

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
            try:
                parts = shlex.split(line)
            except ValueError:
                print(f"[model-dl] Skipping unparsable line: {raw!r}", file=sys.stderr)
                continue
            if len(parts) < 3:
                print(f"[model-dl] Skipping short line (need: repo path subfolder [name]): {raw!r}", file=sys.stderr)
                continue

            repo_id   = parts[0]
            repo_path = parts[1]          # may contain spaces
            subfolder = parts[2]
            local_name = parts[3] if len(parts) >= 4 else os.path.basename(repo_path)
            yield repo_id, repo_path, subfolder, local_name

def head_content_length(url, headers):
    # Follow redirects; HF resolve URLs may redirect.
    cmd = ["curl", "-sSIL", "-L"] + headers + [url]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        return None
    for line in r.stdout.splitlines():
        if line.lower().startswith("content-length:"):
            try:
                return int(line.split(":", 1)[1].strip())
            except ValueError:
                return None
    return None

def download_one(repo_id, repo_path, dest_path):
    global last_speed_bps

    encoded_path = quote(repo_path)
    url = f"https://huggingface.co/{repo_id}/resolve/main/{encoded_path}"

    hf_token = os.environ.get("HF_TOKEN")
    headers = ["-H", f"Authorization: Bearer {hf_token}"] if hf_token else []

    # Size + ETA estimate (best-effort)
    size_bytes = head_content_length(url, headers)
    est_bps = last_speed_bps or DEFAULT_EST_BPS
    est_eta = (size_bytes / est_bps) if (size_bytes and est_bps > 0) else None

    print(f"[model-dl] Downloading: {url} -> {dest_path}")
    print(f"[model-dl] size={fmt_bytes(size_bytes)} est_speed={fmt_bytes(est_bps)}/s est_time={fmt_eta(est_eta)}")

    # Download to temp then atomic rename
    tmp_path = dest_path + ".part"

    t0 = time.time()
    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error",
           "--write-out", " done_http=%{http_code} bytes=%{size_download} time=%{time_total}s speed=%{speed_download}B/s\n",
           "-o", tmp_path] + headers + [url]
    try:
        subprocess.run(cmd, check=True)
        os.replace(tmp_path, dest_path)
    except subprocess.CalledProcessError as e:
        print(f"[model-dl] ERROR downloading {url}: {e}", file=sys.stderr)
        try:
            os.remove(tmp_path)
        except FileNotFoundError:
            pass
        return False

    # Update rolling speed estimate using actual file size + wall time
    dt = max(0.001, time.time() - t0)
    actual_size = os.path.getsize(dest_path)
    last_speed_bps = actual_size / dt

    return True

os.makedirs(models_root, exist_ok=True)

ok = True
for repo_id, repo_path, subfolder, local_name in iter_entries(list_file):
    target_dir = os.path.join(models_root, subfolder)
    os.makedirs(target_dir, exist_ok=True)

    out_path = os.path.join(target_dir, local_name)

    if os.path.exists(out_path):
        print(f"[model-dl] Exists, skipping: {out_path}")
        continue

    if not download_one(repo_id, repo_path, out_path):
        ok = False

print("[model-dl] Done.")
raise SystemExit(0 if ok else 1)
PY
then
  echo "###### Model Download Successful #######"
else
  echo "###### Model Download Complete - Errors identified ######"
fi
