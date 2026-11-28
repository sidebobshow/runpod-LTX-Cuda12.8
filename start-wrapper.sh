#!/usr/bin/env bash
set -Eeuo pipefail

# Copy models
SRC=/workspace/models.store
DST=/opt/runpod-slim/ComfyUI/models
(
 rsync -a --info=name2 --ignore-existing "$SRC/" "$DST/" \
  | sed -u 's/^/####### [model-sync] Copying : /'
 if [ $? -eq 0 ]; then
    echo "############### Model Copy Complete ###############"
    echo "# Restart ComfyUI and refresh to update model list"
 else
    echo "[Error] Model copy failed (rsync)"
 fi
) &

# Create comfyui destination folder
mkdir -p /opt/runpod-slim

# Continue with the original Runpod ComfyUI startup
exec /start.sh.base "$@"
