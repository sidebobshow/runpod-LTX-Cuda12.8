#!/usr/bin/env bash
set -euo pipefail

# write-gpu-type.sh
# Writes a *very short* GPU type string like "RTX 5090" to:
#   /opt/runpod-slim/output/data/gpu-type.txt
#
# If no NVIDIA GPU is present, writes "CPU".

OUT="/opt/runpod-slim/output/data/gpu-type.txt"
mkdir -p "$(dirname "$OUT")"

if ! command -v nvidia-smi >/dev/null 2>&1; then
  echo "CPU" > "$OUT"
  exit 0
fi

full_name="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n 1 | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"

# Normalize to exactly the brief type you want.
# Main target example:
#   "NVIDIA GeForce RTX 5090" -> "RTX 5090"
#
# Other reasonable fallbacks:
#   "NVIDIA RTX A6000" -> "RTX A6000"
#   "NVIDIA L40S"      -> "L40S"
short="$full_name"
short="$(echo "$short" | sed -E 's/^NVIDIA[[:space:]]+//')"
short="$(echo "$short" | sed -E 's/^GeForce[[:space:]]+//')"

# If it contains "RTX <digits>", reduce to that exact token pair (e.g., "RTX 5090")
if echo "$short" | grep -Eq 'RTX[[:space:]]+[0-9]{3,4}'; then
  short="$(echo "$short" | sed -En 's/.*(RTX[[:space:]]+[0-9]{3,4}).*/\1/p')"
fi

echo "$short" > "$OUT"
