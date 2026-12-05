#!/usr/bin/env bash
set -Eeuo pipefail

#### Copy Models #####
SRC=/workspace/models.store
DST=/opt/runpod-slim/ComfyUI/models

# Ensure destination model subfolders exist
mkdir -p "$DST"
mkdir -p "$DST/diffusion_models"
mkdir -p "$DST/unet"
mkdir -p "$DST/text_encoders"
mkdir -p "$DST/vae"
mkdir -p "$DST/lora"

if [ -d "$SRC/diffusion_models" ]; then
  rsync -ah --info=progress,name2 --ignore-existing \
    "$SRC/diffusion_models/" "$DST/diffusion_models/" \
    | sed -u 's/^/####### [model-sync] Copying diffusion_models : /'
fi

if [ -d "$SRC/unet" ]; then
  rsync -ah --info=progress,name2 --ignore-existing \
    "$SRC/unet/" "$DST/unet/" \
    | sed -u 's/^/####### [model-sync] Copying unet : /'
fi

if [ -d "$SRC/text_encoders" ]; then
  rsync -ah --info=progress,name2 --ignore-existing \
    "$SRC/text_encoders/" "$DST/text_encoders/" \
    | sed -u 's/^/####### [model-sync] Copying text_encoders : /'
fi

if [ -d "$SRC/vae" ]; then
  rsync -ah --info=progress,name2 --ignore-existing \
    "$SRC/vae/" "$DST/vae/" \
    | sed -u 's/^/####### [model-sync] Copying vae : /'
fi

echo "############## Main Model Transfer Complete ##############"

# lora in background - moved to loras.bak to prevent copy for now
if [ -d "$SRC/loras" ]; then
  (
    rsync -ah --info=progress,name2 --ignore-existing \
      "$SRC/loras/" "$DST/loras/" \
      | sed -u 's/^/####### [model-sync] Copying lora : /'
    if [ $? -eq 0 ]; then
      echo "############### Lora Copy Complete ###############"
    else
      echo "[Error] Model copy failed (rsync: lora)"
    fi
  ) &
fi

