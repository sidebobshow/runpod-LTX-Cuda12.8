#!/usr/bin/env bash
set -Eeuo pipefail

echo "[boot] start-scripts.sh begin"

###############################################################################
# 1) Fetch model lists (FAIL-FAST, prints the exact URL being fetched)
###############################################################################
mkdir -p /workspace/runpod-slim/asset-lists

# Get list names from template env vars
: "${MODEL_LIST_NAME:?MODEL_LIST_NAME is not set (e.g. model-list-qwen.txt)}"
: "${LORA_LIST_NAME:?LORA_LIST_NAME is not set (e.g. lora-list-qwen.txt)}"

model_list_file="$MODEL_LIST_NAME"
lora_list_file="$LORA_LIST_NAME"


# Download template lists
/usr/local/bin/download-asset-list.sh "$model_list_file"
/usr/local/bin/download-asset-list.sh "$lora_list_file"

# Download optional lists
/usr/local/bin/download-asset-list.sh "model-list-optional.txt"
/usr/local/bin/download-asset-list.sh "lora-list-optional.txt"


###############################################################################
# 2) Download assets
###############################################################################
/usr/local/bin/download-assets.sh "$model_list_file"
/usr/local/bin/download-assets.sh "$lora_list_file" &

###############################################################################
# 3) Optional background helpers
###############################################################################
/usr/local/bin/pod-mem-log.sh &
/usr/local/bin/auto-stop-idle.sh &

echo "[boot] start-scripts.sh done"
