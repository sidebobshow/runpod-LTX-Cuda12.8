#!/usr/bin/env bash
set -Eeuo pipefail

###############################################################################
# 1) Sync scripts/*.sh from GitHub to /usr/local/bin (FAIL-FAST)
###############################################################################
echo "[boot] Syncing scripts/*.sh from GitHub -> /usr/local/bin"

curl --retry 5 --retry-delay 2 --retry-connrefused --max-time 20 -fsSL \
  -H 'User-Agent: runpod-startup' \
  "https://api.github.com/repos/sidebobshow/runpod-LTX-Cuda12.8/contents/scripts?ref=main" \
| python3 -c 'import sys,json; data=json.load(sys.stdin);
urls=[i["download_url"] for i in data if i.get("type")=="file" and i.get("name","").endswith(".sh") and i.get("download_url")];
assert urls, "no .sh download_url entries found";
print("\n".join(urls))' \
| while read -r url; do
    name="$(basename "$url")"
    echo "[boot] script: $name"
    curl --retry 5 --retry-delay 2 --retry-connrefused --max-time 60 -fsSL \
      "$url" -o "/usr/local/bin/$name.tmp"
    mv -f "/usr/local/bin/$name.tmp" "/usr/local/bin/$name"
    chmod +x "/usr/local/bin/$name"
  done

command -v download-assets.sh >/dev/null || { echo "[boot] ERROR: download-assets.sh missing after sync" >&2; exit 22; }
echo "[boot] Script sync OK"

###############################################################################
# 2) Fetch model lists (FAIL-FAST, prints the exact URL being fetched)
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
# 3) Download assets
###############################################################################
/usr/local/bin/download-assets.sh "$model_list_file"
/usr/local/bin/download-assets.sh "$lora_list_file" &

###############################################################################
# 4) Optional background helpers
###############################################################################
/usr/local/bin/pod-mem-log.sh &
/usr/local/bin/auto-stop-mtime.sh &

###############################################################################
# 5) Hand off to the original Runpod ComfyUI startup
###############################################################################
exec /start.sh.base "$@"
