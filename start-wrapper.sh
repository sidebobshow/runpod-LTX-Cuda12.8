#!/usr/bin/env bash
set -Eeuo pipefail

# Copy models
/usr/local/bin/copy-models.sh

# Download lora
/usr/local/bin/download-lora.sh &

# Start memory logger
/usr/local/bin/pod-mem-log.sh &

# Create comfyui destination folder
mkdir -p /opt/runpod-slim

# Continue with the original Runpod ComfyUI startup
exec /start.sh.base "$@"


