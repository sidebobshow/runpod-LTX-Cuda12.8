#!/usr/bin/env bash
set -euo pipefail

# download-optional-assets.sh (HF-only via huggingface_hub + hf_xet when available; no progress spam)
#
# Interactive-only:
#   download-optional-assets.sh [models_root]
#
# Reads optional lists:
#   /opt/runpod-slim/asset-lists/model-list-optional.txt
#   /opt/runpod-slim/asset-lists/lora-list-optional.txt
#
# List format:
#   hf  owner/repo  local_name  local_subfolder  path_in_repo
#
# Shows a numbered menu ("owner/repo :: local_name") and downloads ONE selection.
# Uses /dev/tty for input so it works even if stdin is odd.

ASSET_LISTS_DIR="/opt/runpod-slim/asset-lists"
OPTIONAL_MODEL_LIST="${ASSET_LISTS_DIR}/model-list-optional.txt"
OPTIONAL_LORA_LIST="${ASSET_LISTS_DIR}/lora-list-optional.txt"

MODELS_ROOT="${1:-/opt/runpod-slim/ComfyUI/models}"
mkdir -p "$MODELS_ROOT"

python3 - "$OPTIONAL_MODEL_LIST" "$OPTIONAL_LORA_LIST" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, shutil, time
from huggingface_hub import hf_hub_download

opt_model = sys.argv[1]
opt_lora  = sys.argv[2]
models_root = sys.argv[3]

def iter_entries(path):
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return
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
                continue
            yield parts, raw

items = []
for p in (opt_model, opt_lora):
    for parts, raw in iter_entries(p) or []:
        if len(parts) >= 5 and parts[0].lower() == "hf":
            items.append(parts)

if not items:
    print("[dl] No optional items found (missing/empty optional list files).", file=sys.stderr)
    raise SystemExit(0)

print("Choose an item to download:")
for idx, parts in enumerate(items, start=1):
    repo_id = parts[1]
    local_name = parts[2]
    print(f"  {idx:3d}) {repo_id} :: {local_name}")

print("Enter number: ", end="", flush=True)
with open("/dev/tty", "r") as t:
    choice = t.readline().strip()

if not choice.isdigit():
    print("[dl] Invalid selection.", file=sys.stderr)
    raise SystemExit(2)

n = int(choice)
if n < 1 or n > len(items):
    print("[dl] Selection out of range.", file=sys.stderr)
    raise SystemExit(2)

parts = items[n-1]
repo_id    = parts[1]
local_name = parts[2]
subfolder  = parts[3]
repo_path  = parts[4]

out_dir = os.path.join(models_root, subfolder)
os.makedirs(out_dir, exist_ok=True)
out_path = os.path.join(out_dir, local_name)

if os.path.exists(out_path):
    print(f"[dl] Exists, skipping: {out_path}")
    raise SystemExit(0)

tag = f"hf {repo_id}:{repo_path}"
print(f"[dl] {tag} -> {out_path}")

tmp_path = out_path + ".part"
t0 = time.time()

try:
    cached_path = hf_hub_download(repo_id=repo_id, filename=repo_path)
except Exception as e:
    print(f"[dl] ERROR: hf_hub_download failed for {tag}: {e}", file=sys.stderr)
    raise SystemExit(1)

try:
    shutil.copyfile(cached_path, tmp_path)
    os.replace(tmp_path, out_path)
except Exception as e:
    print(f"[dl] ERROR: failed to place file for {tag}: {e}", file=sys.stderr)
    try:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)
    except Exception:
        pass
    raise SystemExit(1)

dt = max(0.001, time.time() - t0)
size = os.path.getsize(out_path)
speed = int(size / dt)
print(f"[dl] done bytes={size} wall_time={dt:.3f}s speed={speed}B/s")
print("[dl] Done.")
PY
