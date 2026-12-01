#!/usr/bin/env bash
set -Eeuo pipefail

# Download models
/usr/local/bin/download-models.sh

# Download lora
/usr/local/bin/download-lora.sh &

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


