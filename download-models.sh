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
import sys, os, shlex, subprocess
from urllib.parse import quote

list_file = sys.argv[1]
models_root = sys.argv[2]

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

def download_one(repo_id, repo_path, dest_path):
    encoded_path = quote(repo_path)
    url = f"https://huggingface.co/{repo_id}/resolve/main/{encoded_path}"
    print(f"[model-dl] Downloading: {url} -> {dest_path}")

    headers = []
    hf_token = os.environ.get("HF_TOKEN")
    if hf_token:
        headers = ["-H", f"Authorization: Bearer {hf_token}"]

    # Download to a temp file, then atomic rename, so partial downloads don't look "done"
    tmp_path = dest_path + ".part"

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

os.makedirs(models_root, exist_ok=True)

for repo_id, repo_path, subfolder, local_name in iter_entries(list_file):
    # Keep it safely inside MODELS_ROOT
    target_dir = os.path.join(models_root, subfolder)
    os.makedirs(target_dir, exist_ok=True)

    out_path = os.path.join(target_dir, local_name)

    if os.path.exists(out_path):
        print(f"[model-dl] Exists, skipping: {out_path}")
        continue

    download_one(repo_id, repo_path, out_path)

print("[model-dl] Done.")
PY
then
  echo "###### Model Download Successful #######"
else
  echo "###### Model Download Complete - Errors identified ######"
fi
