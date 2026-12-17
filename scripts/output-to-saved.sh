#!/usr/bin/env bash
set -euo pipefail

SRC="/opt/runpod-slim/output/.move_to_saved"
DST="/workspace/saved"

mkdir -p "$SRC" "$DST"

while true; do
  # only move files that haven't changed recently (older than ~12s)
  find "$SRC" -maxdepth 1 -type f -mmin +0.2 \
    \( -name '*.png' -o -name '*.jpg' -o -name '*.webp' -o -name '*.mp4' -o -name '*.webm' \) \
    -print0 2>/dev/null \
  | while IFS= read -r -d '' f; do
      base="$(basename "$f")"
      cp -f "$f" "$DST/$base.part" && mv -f "$DST/$base.part" "$DST/$base" && rm -f "$f" \
        || echo "[mover] failed: $f" >&2
    done

  sleep 5
done
