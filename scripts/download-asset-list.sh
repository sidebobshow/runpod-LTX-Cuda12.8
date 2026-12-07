#!/usr/bin/env bash
set -euo pipefail

BASE_URL="https://raw.githubusercontent.com/sidebobshow/runpod-LTX-Cuda12.8/main/asset-lists"
OUT_DIR="/opt/runpod-slim/ComfyUI/asset-lists"

LIST_NAME="${1:-}"
[[ -n "$LIST_NAME" ]] || { echo "[boot] ERROR: missing list filename argument (e.g. model-list-qwen.txt)" >&2; exit 22; }

mkdir -p "$OUT_DIR"

URL="${BASE_URL}/${LIST_NAME}"
OUT="${OUT_DIR}/${LIST_NAME}"

echo "[boot] Fetching asset list:"
echo "[boot]   URL=$URL"
echo "[boot]   -> $OUT"

curl -fsSL "$URL" -o "$OUT"
echo "[boot] Asset list fetched OK ($(wc -l < "$OUT") lines)"
