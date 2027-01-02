#!/usr/bin/env bash
set -euo pipefail

# clean-output-folders.sh
#
# Lists numeric folders under /workspace/runpod-slim/output/ oldest -> newest (by mtime),
# numbers them, prompts for which one to delete.
# - Enter a number to delete that folder
# - Enter 'q' to quit
# - Asks "are you sure? y/n" before deleting

BASE="${BASE:-/workspace/runpod-slim/output}"

if [[ ! -d "$BASE" ]]; then
  echo "Base folder not found: $BASE" >&2
  exit 1
fi

while true; do
  echo
  echo "Scanning: $BASE"
  echo "Oldest -> newest (by modification time)"
  echo

  # Build an array of numeric dirs sorted by mtime (oldest first)
  mapfile -t dirs < <(
    find "$BASE" -maxdepth 1 -mindepth 1 -type d -printf '%T@ %f\n' \
      | awk '$2 ~ /^[0-9]+$/ {print}' \
      | sort -n \
      | awk '{print $2}'
  )

  if (( ${#dirs[@]} == 0 )); then
    echo "(no numeric folders found)"
    exit 0
  fi

  # Print numbered list
  for i in "${!dirs[@]}"; do
    d="${dirs[$i]}"
    idx=$((i+1))
    # show mtime + size for context
    mtime="$(stat -c '%y' "$BASE/$d" 2>/dev/null | cut -d'.' -f1 || true)"
    size="$(du -sh "$BASE/$d" 2>/dev/null | awk '{print $1}' || true)"
    printf "%3d) %-12s  mtime=%s  size=%s\n" "$idx" "$d" "$mtime" "$size"
  done

  echo
  read -r -p "Enter number to delete, or 'q' to quit: " choice

  if [[ "$choice" == "q" || "$choice" == "Q" ]]; then
    echo "Quit."
    exit 0
  fi

  if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
    echo "Invalid input: $choice"
    continue
  fi

  if (( choice < 1 || choice > ${#dirs[@]} )); then
    echo "Out of range."
    continue
  fi

  target="${dirs[$((choice-1))]}"
  target_path="$BASE/$target"

  echo
  echo "Selected: $target_path"
  read -r -p "Are you sure you want to DELETE this folder? (y/n): " yn
  case "$yn" in
    y|Y)
      rm -rf -- "$target_path"
      echo "Deleted: $target_path"
      ;;
    *)
      echo "Cancelled."
      ;;
  esac
done
