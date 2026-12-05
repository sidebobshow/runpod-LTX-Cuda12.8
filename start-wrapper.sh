#!/usr/bin/env bash
set -Eeuo pipefail

# Download model lists
mkdir -p /workspace/runpod-slim

MODEL_LIST_URL="https://raw.githubusercontent.com/sidebobshow/runpod-LTX-Cuda12.8/main/model-list.txt"
TMP="/workspace/runpod-slim/model-list.txt.tmp"
DEST="/workspace/runpod-slim/model-list.txt"

echo "[boot] Updating model-list.txt from GitHub..."
if curl -fsSL "$MODEL_LIST_URL" -o "$TMP"; then
  mv -f "$TMP" "$DEST"
  echo "[boot] model-list.txt updated ($(wc -l < "$DEST") lines)"
else
  rm -f "$TMP" 2>/dev/null || true
  echo "[boot] WARNING: could not fetch model-list.txt; using existing $DEST if present" >&2
fi

MODEL_LIST_URL="https://raw.githubusercontent.com/sidebobshow/runpod-LTX-Cuda12.8/main/lora-list.txt"
TMP="/workspace/runpod-slim/lora-list.txt.tmp"
DEST="/workspace/runpod-slim/lora-list.txt"

echo "[boot] Updating lora-list.txt from GitHub..."
if curl -fsSL "$MODEL_LIST_URL" -o "$TMP"; then
  mv -f "$TMP" "$DEST"
  echo "[boot] lora-list.txt updated ($(wc -l < "$DEST") lines)"
else
  rm -f "$TMP" 2>/dev/null || true
  echo "[boot] WARNING: could not fetch lora-list.txt; using existing $DEST if present" >&2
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


