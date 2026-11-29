#!/usr/bin/env bash
set -Eeuo pipefail

# Copy models
SRC=/workspace/models.store
DST=/opt/runpod-slim/ComfyUI/models

# 1) diffusion_models (foreground, stop on error)
if [ -d "$SRC/diffusion_models" ]; then
  rsync -a --info=name2 --ignore-existing \
    "$SRC/diffusion_models/" "$DST/diffusion_models/" \
    | sed -u 's/^/####### [model-sync] Copying diffusion_models : /'
  if [ $? -ne 0 ]; then
    echo "[Error] Model copy failed (rsync: diffusion_models)"
    exit 1
  fi
fi

# 2) unet (foreground, stop on error)
if [ -d "$SRC/unet" ]; then
  rsync -a --info=name2 --ignore-existing \
    "$SRC/unet/" "$DST/unet/" \
    | sed -u 's/^/####### [model-sync] Copying unet : /'
  if [ $? -ne 0 ]; then
    echo "[Error] Model copy failed (rsync: unet)"
    exit 1
  fi
fi

# 3) text_encoders (foreground, stop on error)
if [ -d "$SRC/text_encoders" ]; then
  rsync -a --info=name2 --ignore-existing \
    "$SRC/text_encoders/" "$DST/text_encoders/" \
    | sed -u 's/^/####### [model-sync] Copying text_encoders : /'
  if [ $? -ne 0 ]; then
    echo "[Error] Model copy failed (rsync: text_encoders)"
    exit 1
  fi
fi

# 4) vae (foreground, stop on error)
if [ -d "$SRC/vae" ]; then
  rsync -a --info=name2 --ignore-existing \
    "$SRC/vae/" "$DST/vae/" \
    | sed -u 's/^/####### [model-sync] Copying vae : /'
  if [ $? -ne 0 ]; then
    echo "[Error] Model copy failed (rsync: vae)"
    exit 1
  fi
fi

# 5) lora (background)
if [ -d "$SRC/lora" ]; then
  (
    rsync -a --info=name2 --ignore-existing \
      "$SRC/lora/" "$DST/lora/" \
      | sed -u 's/^/####### [model-sync] Copying lora : /'
    if [ $? -eq 0 ]; then
      echo "############### Lora Copy Complete ###############"
    else
      echo "[Error] Model copy failed (rsync: lora)"
    fi
  ) &
fi

echo "############### Model Copy (core types) Complete ###############"
echo "# diffusion_models, unet, text_encoders, vae copied in foreground"
echo "# lora copy (if any) running in background"

# Create comfyui destination folder
mkdir -p /opt/runpod-slim

# Continue with the original Runpod ComfyUI startup
exec /start.sh.base "$@"

# Start memory logger
/usr/local/bin/pod-mem-log.sh &

