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
mkdir -p /workspace/runpod-slim

if [[ -z "${MODEL_LIST_URL:-}" ]]; then
  echo "[boot] ERROR: MODEL_LIST_URL is empty/unset" >&2
  exit 22
fi
echo "[boot] Fetching model list:"
echo "[boot]   MODEL_LIST_URL=$MODEL_LIST_URL"
echo "[boot]   -> /workspace/runpod-slim/model-list.txt"
curl -fSL "$MODEL_LIST_URL" -o /workspace/runpod-slim/model-list.txt
echo "[boot] Model list fetched OK ($(wc -l < /workspace/runpod-slim/model-list.txt) lines)"

if [[ -z "${LORA_LIST_URL:-}" ]]; then
  echo "[boot] ERROR: LORA_LIST_URL is empty/unset" >&2
  exit 22
fi
echo "[boot] Fetching lora list:"
echo "[boot]   LORA_LIST_URL=$LORA_LIST_URL"
echo "[boot]   -> /workspace/runpod-slim/lora-list.txt"
curl -fSL "$LORA_LIST_URL" -o /workspace/runpod-slim/lora-list.txt
echo "[boot] Lora list fetched OK ($(wc -l < /workspace/runpod-slim/lora-list.txt) lines)"

###############################################################################
# 3) Download assets
###############################################################################
/usr/local/bin/download-assets.sh /workspace/runpod-slim/model-list.txt
/usr/local/bin/download-assets.sh /workspace/runpod-slim/lora-list.txt &

###############################################################################
# 4) Optional background helpers
###############################################################################
/usr/local/bin/pod-mem-log.sh &
/usr/local/bin/auto-stop-mtime.sh &

###############################################################################
# 5) Hand off to the original Runpod ComfyUI startup
###############################################################################
exec /start.sh.base "$@"
