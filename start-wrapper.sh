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

# Check startup-scripts.sh downloaded and run
command -v startup-scripts.sh >/dev/null || { echo "[boot] ERROR: startup-scripts.sh missing" >&2; exit 22; }
startup-scripts.sh

###############################################################################
# 2) Hand off to the original Runpod ComfyUI startup
###############################################################################
exec /start.sh.base "$@"
