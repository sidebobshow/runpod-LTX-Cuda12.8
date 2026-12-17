#!/usr/bin/env bash
set -Eeuo pipefail

echo "[boot] start-scripts.sh begin"

mkdir -p /workspace/runpod-slim/asset-lists

################# Download all asset-lists ##############
download-asset-lists.sh 

################# Download models ###################
# If either list name is missing/blank, skip model downloads for fast boot
if [[ -z "${MODEL_LIST_NAME:-}" || -z "${LORA_LIST_NAME:-}" ]]; then
  echo "[boot] MODEL_LIST_NAME/LORA_LIST_NAME not set -> skipping model/lora downloads"
else
  echo "[boot] Using lists: MODEL_LIST_NAME=$MODEL_LIST_NAME LORA_LIST_NAME=$LORA_LIST_NAME"

  download-assets.sh "$MODEL_LIST_NAME"
  download-assets.sh "$LORA_LIST_NAME" &
fi

############## Additional background helpers #############
mkdir -p /workspace/runpod-slim/output/.temp

pod-mem-log.sh &
auto-stop-idle.sh &

echo "[boot] startup-scripts done"

