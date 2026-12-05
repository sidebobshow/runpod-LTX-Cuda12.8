#!/usr/bin/env bash
set -Eeuo pipefail

############################# Download custom scripts ##############################
# Downloads files from github scripts folder to /usr/local/bin and makes executable

curl -fsSL -H 'User-Agent: runpod-startup' \
  "https://api.github.com/repos/sidebobshow/runpod-LTX-Cuda12.8/contents/scripts?ref=main" || true | \
python3 - <<'PY' 2>/dev/null \
| while read -r url; do
import json,sys
data=json.load(sys.stdin)
for i in data:
  if i.get("type")=="file" and i["name"].endswith(".sh"):
    print(i["download_url"])
PY
  f="/usr/local/bin/$(basename "$url")"
  curl -fsSL "$url" -o "$f.tmp" && mv -f "$f.tmp" "$f" && chmod +x "$f" || rm -f "$f.tmp"
done || echo "[boot] WARNING: script sync failed; using baked scripts" >&2


###################### Update model lists #########################
# Gets model list location on github from template environment vars
if [[ -n "${MODEL_LIST_URL:-}" ]]; then
  echo "[boot] Fetching model list from MODEL_LIST_URL"
  curl -fsSL "$MODEL_LIST_URL" -o /workspace/runpod-slim/model-list.txt
fi

if [[ -n "${LORA_LIST_URL:-}" ]]; then
  echo "[boot] Fetching lora list from LORA_LIST_URL"
  curl -fsSL "$LORA_LIST_URL" -o /workspace/runpod-slim/lora-list.txt
fi

################## Download models as per list files ####################
/usr/local/bin/download-assets.sh /workspace/runpod-slim/model-list.txt
/usr/local/bin/download-assets.sh /workspace/runpod-slim/lora-list.txt

# Start memory logger
/usr/local/bin/pod-mem-log.sh &

# Start auto-stop watchdog in the background
/usr/local/bin/auto-stop-mtime.sh &

# Create comfyui destination folder
mkdir -p /opt/runpod-slim

# Continue with the original Runpod ComfyUI startup
exec /start.sh.base "$@"


