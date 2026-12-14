#!/usr/bin/env bash
set -euo pipefail

BASE_URL="https://raw.githubusercontent.com/sidebobshow/runpod-LTX-Cuda12.8/main/asset-lists"
OUT_DIR="/opt/runpod-slim/asset-lists"

mkdir -p "$OUT_DIR"

# List all files in asset-lists/ via GitHub API (same technique you use for scripts sync)
curl --retry 5 --retry-delay 2 --retry-connrefused --max-time 20 -fsSL \
  -H 'User-Agent: runpod-startup' \
  "https://api.github.com/repos/sidebobshow/runpod-LTX-Cuda12.8/contents/asset-lists?ref=main" \
| python3 -c 'import sys,json; data=json.load(sys.stdin);
urls=[i["download_url"] for i in data if i.get("type")=="file" and i.get("name","").endswith(".txt") and i.get("download_url")];
assert urls, "no .txt download_url entries found in asset-lists/";
print("\n".join(urls))' \
| while read -r url; do
    name="$(basename "$url")"
    echo "[boot] list: $name"
    curl --retry 5 --retry-delay 2 --retry-connrefused --max-time 60 -fsSL \
      "$url" -o "${OUT_DIR}/${name}.tmp"
    mv -f "${OUT_DIR}/${name}.tmp" "${OUT_DIR}/${name}"
  done

echo "[boot] Asset-lists sync OK -> $OUT_DIR"
