#!/usr/bin/env bash
set -euo pipefail

# Defaults: list file and destination directory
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
import sys, os, shlex, subprocess
from urllib.parse import quote

list_file = sys.argv[1]
dest_dir = sys.argv[2]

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
            repo_path = parts[1]                    # may contain spaces
            local_name = parts[2] if len(parts) >= 3 else os.path.basename(repo_path)
            yield repo_id, repo_path, local_name

def download_one(repo_id, repo_path, local_path):
    # URL-encode only the repo_path segment (handles spaces, parentheses, etc.)
    encoded_path = quote(repo_path)
    url = f"https://huggingface.co/{repo_id}/resolve/main/{encoded_path}"
    print(f"[lora-dl] Downloading: {url} -> {local_path}")
    headers = []
    hf_token = os.environ.get("HF_TOKEN")
    if hf_token:
        headers = ["-H", f"Authorization: Bearer {hf_token}"]

    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error", "-o", local_path] + headers + [url]
    try:
        subprocess.run(cmd, check=True)
    except subprocess.CalledProcessError as e:
        print(f"[lora-dl] ERROR downloading {url}: {e}", file=sys.stderr)
        # Remove partial file if any
        try:
            os.remove(local_path)
        except FileNotFoundError:
            pass

os.makedirs(dest_dir, exist_ok=True)

for repo_id, repo_path, local_name in iter_entries(list_file):
    out_path = os.path.join(dest_dir, local_name)
    if os.path.exists(out_path):
        print(f"[lora-dl] Exists, skipping: {out_path}")
        continue
    download_one(repo_id, repo_path, out_path)

print("[lora-dl] Done.")
PY
then
   echo "###### Lora Download Successful #######"
else
   echo "###### Lora Download Complete - Errors identified ######"
fi

