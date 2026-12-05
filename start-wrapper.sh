#!/usr/bin/env bash
set -Eeuo pipefail

############################# Download custom scripts ##############################
# Downloads *.sh from GitHub scripts folder to /usr/local/bin and makes executable (best-effort)

curl -fsSL -H 'User-Agent: runpod-startup' \
  "https://api.github.com/repos/sidebobshow/runpod-LTX-Cuda12.8/contents/scripts?ref=main" \
| python3 - <<'PY' 2>/dev/null \
| while read -r url; do
import json,sys
for i in json.load(sys.stdin):
    if i.get("type")=="file" and i.get("name","").endswith(".sh") and i.get("download_url"):
        print(i["download_url"])
PY
  name="$(basename "$url")"
  echo "[boot] script: $name"
  curl -fsSL "$url" -o "/usr/local/bin/$name.tmp" \
    && mv -f "/usr/local/bin/$name.tmp" "/usr/local/bin/$name" \
    && chmod +x "/usr/local/bin/$name" \
    || rm -f "/usr/local/bin/$name.tmp"
done || echo "[boot] WARNING: script sync failed; using baked scripts" >&2

###################### Update model lists #########################
mkdir -p /workspace/runpod-slim

if [[ -n "${MODEL_LIST_URL:-}" ]]; then
  echo "[boot] Fetching model list:"
  echo "[boot]   MODEL_LIST_URL=$MODEL_LIST_URL"
  echo "[boot]   -> /workspace/runpod-slim/model-list.txt"
  curl -fSL "$MODEL_LIST_URL" -o /workspace/runpod-slim/model-list.txt
  echo "[boot] Model list fetched OK ($(wc -l < /workspace/runpod-slim/model-list.txt) lines)"
else
  echo "[boot] ERROR: MODEL_LIST_URL is empty/unset" >&2
  exit 22
fi

if [[ -n "${LORA_LIST_URL:-}" ]]; then
  echo "[boot] Fetching lora list:"
  echo "[boot]   LORA_LIST_URL=$LORA_LIST_URL"
  echo "[boot]   -> /workspace/runpod-slim/lora-list.txt"
  curl -fSL "$LORA_LIST_URL" -o /workspace/runpod-slim/lora-list.txt
  echo "[boot] Lora list fetched OK ($(wc -l < /workspace/runpod-slim/lora-list.txt) lines)"
else
  echo "[boot] NOTE: LORA_LIST_URL is empty/unset" >&2
  exit 22
fi


################## Download models as per list files ####################
/usr/local/bin/download-assets.sh /workspace/runpod-slim/model-list.txt
/usr/local/bin/download-assets.sh /workspace/runpod-slim/lora-list.txt &

# Start memory logger
/usr/local/bin/pod-mem-log.sh &

# Start auto-stop watchdog in the background
/usr/local/bin/auto-stop-mtime.sh &

# Continue with the original Runpod ComfyUI startup
exec /start.sh.base "$@"
