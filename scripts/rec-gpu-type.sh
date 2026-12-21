#!/usr/bin/env bash
set -euo pipefail

OUT="/workspace/runpod-slim/output/data/gpu-type.txt"
mkdir -p "$(dirname "$OUT")"

if ! command -v nvidia-smi >/dev/null 2>&1; then
  echo "CPU" > "$OUT"
  exit 0
fi

# Full GPU name, first GPU only
nvidia-smi --query-gpu=name --format=csv,noheader | head -n 1 \
  | tr -d '\r' \
  | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' \
  > "$OUT"
