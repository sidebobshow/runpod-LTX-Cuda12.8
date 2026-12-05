#!/usr/bin/env bash
set -euo pipefail

LIST_FILE="${1:-/workspace/runpod-slim/lora-list.txt}"
DEST_DIR="${2:-/opt/runpod-slim/ComfyUI/models/loras}"

if [[ ! -f "$LIST_FILE" ]]; then
  echo "[lora-dl] List file not found: $LIST_FILE (nothing to download, exiting)"
  exit 0
fi

mkdir -p "$DEST_DIR"

if [[ -z "${HF_TOKEN:-}" ]]; then
  echo "[lora-dl] WARNING: HF_TOKEN not set; private/gated models may 404." >&2
fi

echo "[lora-dl] Using list: $LIST_FILE"
echo "[lora-dl] Destination: $DEST_DIR"

if python3 - "$LIST_FILE" "$DEST_DIR" <<'PY'
import sys, os, shlex, subprocess, time, math
from urllib.parse import quote

list_file = sys.argv[1]
dest_dir = sys.argv[2]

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
            # allow inline comments starting with ' #'
            hash_pos = line.find(" #")
            if hash_pos != -1:
                line = line[:hash_pos].rstrip()
                if not line:
                    continue
            try:
                parts = shlex.split(line)
            except ValueError:
                print(f"[lora-dl] Skipping unparsable line: {raw!r}", file=sys.stderr)
                continue
            if len(parts) < 2:
                print(f"[lora-dl] Skipping short line: {raw!r}", file=sys.stderr)
                continue
            repo_id = parts[0]
            repo_path = parts[1]  # may contain spaces
            local_name = parts[2] if len(parts) >= 3 else os.path.basename(repo_path)
            yield repo_id, repo_path, local_name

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

def download_one(repo_id, repo_path, local_path):
    global last_speed_bps

    encoded_path = quote(repo_path)
    url = f"https://huggingface.co/{repo_id}/resolve/main/{encoded_path}"

    hf_token = os.environ.get("HF_TOKEN")
    headers = ["-H", f"Authorization: Bearer {hf_token}"] if hf_token else []

    size_bytes = head_content_length(url, headers)
    est_bps = last_speed_bps or DEFAULT_EST_BPS
    est_eta = (size_bytes / est_bps) if (size_bytes and est_bps > 0) else None

    print(f"[lora-dl] Downloading: {url} -> {local_path}")
    print(f"[lora-dl] size={fmt_bytes(size_bytes)} est_speed={fmt_bytes(est_bps)}/s est_time={fmt_eta(est_eta)}")

    tmp_path = local_path + ".part"

    t0 = time.time()
    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error", "-o", tmp_path] + headers + [url]
    try:
        subprocess.run(cmd, check=True)
        os.replace(tmp_path, local_path)
    except subprocess.CalledProcessError as e:
        print(f"[lora-dl] ERROR downloading {url}: {e}", file=sys.stderr)
        try:
            os.remove(tmp_path)
        except FileNotFoundError:
            pass
        return False

    dt = max(0.001, time.time() - t0)
    actual_size = os.path.getsize(local_path)
    actual_bps = actual_size / dt
    last_speed_bps = actual_bps

    print(f"[lora-dl] Done: bytes={actual_size} time={dt:.1f}s speed={int(actual_bps)}B/s -> {local_path}")
    return True

os.makedirs(dest_dir, exist_ok=True)

ok = True
for repo_id, repo_path, local_name in iter_entries(list_file):
    out_path = os.path.join(dest_dir, local_name)
    if os.path.exists(out_path):
        print(f"[lora-dl] Exists, skipping: {out_path}")
        continue
    if not download_one(repo_id, repo_path, out_path):
        ok = False

print("[lora-dl] Done.")
raise SystemExit(0 if ok else 1)
PY
then
   echo "###### Lora Download Successful #######"
else
   echo "###### Lora Download Complete - Errors identified ######"
fi
