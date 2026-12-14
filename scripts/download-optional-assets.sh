#!/usr/bin/env bash
set -euo pipefail

ASSET_LISTS_DIR="/opt/runpod-slim/asset-lists"
OPTIONAL_MODEL_LIST="${ASSET_LISTS_DIR}/model-list-optional.txt"
OPTIONAL_LORA_LIST="${ASSET_LISTS_DIR}/lora-list-optional.txt"
MODELS_ROOT="${1:-/opt/runpod-slim/ComfyUI/models}"

mkdir -p "$MODELS_ROOT"

python3 - "$OPTIONAL_MODEL_LIST" "$OPTIONAL_LORA_LIST" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, subprocess, time
from urllib.parse import quote

opt_model = sys.argv[1]
opt_lora  = sys.argv[2]
models_root = sys.argv[3]

def parse_list(path):
    items=[]
    if not os.path.exists(path) or os.path.getsize(path)==0:
        return items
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
            # Expect: hf repo local_name subfolder repo_path
            if len(parts) >= 5 and parts[0].lower() == "hf":
                items.append(parts)
    return items

items = parse_list(opt_model) + parse_list(opt_lora)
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

url = f"https://huggingface.co/{repo_id}/resolve/main/{quote(repo_path)}"
tag = f"hf {repo_id}:{repo_path}"

print(f"[dl] {tag} -> {out_path}")

tmp_path = out_path + ".part"
t0 = time.time()

hf_token = os.environ.get("HF_TOKEN")
headers = ["-H", f"Authorization: Bearer {hf_token}"] if hf_token else []

cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error",
       "--write-out", " done_http=%{http_code} bytes=%{size_download} time=%{time_total}s speed=%{speed_download}B/s\n",
       "-o", tmp_path] + headers + [url]

r = subprocess.run(cmd, capture_output=True, text=True)
if r.stdout.strip():
    print(r.stdout, end="")
if r.stderr.strip():
    print(r.stderr, end="", file=sys.stderr)

if r.returncode != 0:
    print(f"[dl] ERROR: {tag}: curl exit={r.returncode}", file=sys.stderr)
    try: os.remove(tmp_path)
    except FileNotFoundError: pass
    raise SystemExit(1)

os.replace(tmp_path, out_path)
dt = max(0.001, time.time() - t0)
size = os.path.getsize(out_path)
print(f"[dl] saved: {out_path} ({size} bytes) wall_time={dt:.3f}s")
print("[dl] Done.")
PY
