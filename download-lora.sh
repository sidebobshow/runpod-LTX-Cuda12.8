#!/usr/bin/env bash
set -euo pipefail

LIST_FILE="${1:-/workspace/runpod-slim/lora-list.txt}"
DEST_DIR="${2:-/opt/runpod-slim/ComfyUI/models/lora}"

[[ -f "$LIST_FILE" ]] || { echo "[lora-dl] List file not found: $LIST_FILE" >&2; exit 1; }

mkdir -p "$DEST_DIR"

echo "[lora-dl] Using list: $LIST_FILE"
echo "[lora-dl] Destination: $DEST_DIR"

python3 - "$LIST_FILE" "$DEST_DIR" <<'PY'
import sys, os, pathlib
from huggingface_hub import hf_hub_download

list_file = sys.argv[1]
dest_dir = pathlib.Path(sys.argv[2])
dest_dir.mkdir(parents=True, exist_ok=True)

def parse_line(line: str):
    line = line.strip()
    if not line or line.startswith("#"):
        return None
    parts = line.split()
    if len(parts) < 2:
        return None
    repo_id = parts[0]
    repo_path = parts[1]
    local_name = parts[2] if len(parts) >= 3 else os.path.basename(repo_path)
    return repo_id, repo_path, local_name

with open(list_file, "r", encoding="utf-8", errors="ignore") as f:
    for raw in f:
        item = parse_line(raw)
        if not item:
            continue
        repo_id, repo_path, local_name = item
        out_path = dest_dir / local_name
        if out_path.exists():
            print(f"[lora-dl] Already exists, skipping: {out_path}")
            continue
        try:
            print(f"[lora-dl] Downloading {repo_id}:{repo_path} -> {out_path}")
            tmp = hf_hub_download(repo_id=repo_id, filename=repo_path)
            os.makedirs(out_path.parent, exist_ok=True)
            os.replace(tmp, out_path)
        except Exception as e:
            print(f"[lora-dl] ERROR {repo_id}:{repo_path} -> {out_path}: {e}", file=sys.stderr)
PY

echo "[lora-dl] Done."
