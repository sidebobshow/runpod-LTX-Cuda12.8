#!/usr/bin/env bash
set -Eeuo pipefail

mkdir -p /workspace/runpod-slim

# Update model list if URL provided
if [[ -n "${MODEL_LIST_URL:-}" ]]; then
  echo "[boot] Fetching model list from MODEL_LIST_URL"
  curl -fsSL "$MODEL_LIST_URL" -o /workspace/runpod-slim/model-list.txt
fi

# Update lora list if URL provided
if [[ -n "${LORA_LIST_URL:-}" ]]; then
  echo "[boot] Fetching lora list from LORA_LIST_URL"
  curl -fsSL "$LORA_LIST_URL" -o /workspace/runpod-slim/lora-list.txt
fi

# Download models
/usr/local/bin/download-assets.sh /workspace/runpod-slim/model-list.txt

# Download lora
/usr/local/bin/download-assets.sh /workspace/runpod-slim/lora-list.txt

# Copy models
#/usr/local/bin/copy-models.sh

# Start memory logger
/usr/local/bin/pod-mem-log.sh &

# Start auto-stop watchdog in the background
/usr/local/bin/auto-stop-mtime.sh &

# Create comfyui destination folder
mkdir -p /opt/runpod-slim

# Continue with the original Runpod ComfyUI startup
exec /start.sh.base "$@"


