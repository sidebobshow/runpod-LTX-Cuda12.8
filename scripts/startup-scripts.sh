#!/usr/bin/env bash
set -Eeuo pipefail

################# Report pod container loaded ###############

echo "[boot] start-scripts.sh begin"
curl -fsS -m 5 -d "[start.sh] Container loaded. Loading main models" https://ntfy.sh/runpodservertimer >/dev/null 2>&1 || true

################## Start log watcher ##################

comfy-log-nfty.sh &

################# Download all asset-lists ##############

mkdir -p /workspace/runpod-slim/asset-lists
comfy-get-assets-lists.sh 

################# Download models ###################

# If either list name is missing/blank, skip model downloads for fast boot
if [[ -z "${MODEL_LIST_NAME:-}" || -z "${LORA_LIST_NAME:-}" ]]; then
  echo "[boot] MODEL_LIST_NAME/LORA_LIST_NAME not set -> skipping model/lora downloads"
else
  echo "[boot] Using lists: MODEL_LIST_NAME=$MODEL_LIST_NAME LORA_LIST_NAME=$LORA_LIST_NAME"

  comfy-get-assets.sh "$MODEL_LIST_NAME"
  comfy-get-assets.sh "$LORA_LIST_NAME" &
fi

############## Set Comfyui Args #############

echo "# ComfyUI additional arguments file - overwritten by /usr/local/bin/startup-scripts.sh" > /workspace/runpod-slim/comfyui_args.txt
echo "--user-directory /workspace/user" >> /workspace/runpod-slim/comfyui_args.txt
echo "--output-directory /workspace/runpod-slim/output" >> /workspace/runpod-slim/comfyui_args.txt
echo "--verbose INFO /tmp/comfyui.log" >> /workspace/runpod-slim/comfyui_args.txt

############## Additional background helpers #############

pod-gpu-type.sh
pod-mem-log.sh &
pod-auto-stop.sh &
#comfy-workflow-nfty.sh &
workflow-backup-auto.sh &

echo "[boot] startup-scripts done"

