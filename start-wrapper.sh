#!/usr/bin/env bash
set -Eeuo pipefail

#### Copy Models #####
SRC=/workspace/models.store
DST=/opt/runpod-slim/ComfyUI/models

mkdir -p "$DST"
if [ -d "$SRC/diffusion_models" ]; then
  mkdir -p "$DST/diffusion_models"
  rsync -a --info=name2 --ignore-existing \
    "$SRC/diffusion_models/" "$DST/diffusion_models/" \
    | sed -u 's/^/####### [model-sync] Copying diffusion_models : /'
fi

if [ -d "$SRC/unet" ]; then
  mkdir -p "$DST/unet"
  rsync -a --info=name2 --ignore-existing \
    "$SRC/unet/" "$DST/unet/" \
    | sed -u 's/^/####### [model-sync] Copying unet : /'
fi

if [ -d "$SRC/text_encoders" ]; then
  mkdir -p "$DST/text_encoders"
  rsync -a --info=name2 --ignore-existing \
    "$SRC/text_encoders/" "$DST/text_encoders/" \
    | sed -u 's/^/####### [model-sync] Copying text_encoders : /'
fi

if [ -d "$SRC/vae" ]; then
  mkdir -p "$DST/vae"
  rsync -a --info=name2 --ignore-existing \
    "$SRC/vae/" "$DST/vae/" \
    | sed -u 's/^/####### [model-sync] Copying vae : /'
fi

echo "############## Main Model Moving Cmplete ##############"
echo "# Starting lora move in background"

# lora in background
if [ -d "$SRC/lora" ]; then
  mkdir -p "$DST/lora"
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


# Create comfyui destination folder
mkdir -p /opt/runpod-slim

# Continue with the original Runpod ComfyUI startup
exec /start.sh.base "$@"

# Start memory logger
/usr/local/bin/pod-mem-log.sh &

