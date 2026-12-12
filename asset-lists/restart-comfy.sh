#!/usr/bin/env bash
set -Eeuo pipefail

cd /opt/runpod-slim/ComfyUI

# Activate venv (don’t print env)
source .venv-cu128/bin/activate

# Stop any existing ComfyUI main.py (ignore if none)
pkill -f "python.*main\.py" || true
sleep 2

# Start ComfyUI (background) and append logs
nohup python main.py \
  --listen 0.0.0.0 \
  --port 8188 \
  --enable-cors-header \
  --user-directory /workspace/user \
  --output-directory /opt/runpod-slim/ComfyUI/output \
  --verbose INFO /tmp/comfyui.log \
  >> /tmp/comfyui.log 2>&1 &

echo "ComfyUI restart triggered. Tail log with: tail -n 50 -f /tmp/comfyui.log"
