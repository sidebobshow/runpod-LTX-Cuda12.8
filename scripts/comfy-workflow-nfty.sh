#!/usr/bin/env bash
set -euo pipefail

# ntfy-dir-watcher.sh
#
# Watches a directory for message files (e.g. nfty20261226_145836.txt),
# posts each file's contents to ntfy, then deletes the file on success.
# Polling interval: 5 seconds.
#
# Assumptions:
# - Workflow writes one message per file into NTFY_DIR
# - Filenames are sortable (your nftyYYYYMMDD_HHMMSS.txt format works great)
#
# Env vars:
#   NTFY_TOPIC     (default: runpodservertimer)
#   NTFY_DIR       (default: /workspace/runpod-slim/output/.nfty.d)
#   POLL_SECS      (default: 5)
#   FILE_GLOB      (default: nfty*.txt)
#   MAX_SEND_CHARS (default: 3500)

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
NTFY_DIR="${NTFY_DIR:-/workspace/runpod-slim/output/.nfty.d}"
POLL_SECS="${POLL_SECS:-5}"
FILE_GLOB="${FILE_GLOB:-nfty*.txt}"
MAX_SEND_CHARS="${MAX_SEND_CHARS:-3500}"

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }

post() {
  local msg="$1"
  command -v curl >/dev/null 2>&1 || return 0
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1
}

mkdir -p "$NTFY_DIR"

# Optional startup ping (comment out if you don't want it)
curl -fsS -m 5 -d "[ntfy-dir-watcher] watching ${NTFY_DIR} (${FILE_GLOB})" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true

while true; do
  # Collect candidates; sort for deterministic order
  mapfile -t files < <(ls -1 "${NTFY_DIR}"/${FILE_GLOB} 2>/dev/null | sort || true)

  for f in "${files[@]}"; do
    [[ -f "$f" ]] || continue

    # Read content (strip CR), truncate to avoid huge posts
    msg="$(tr -d '\r' < "$f" | head -c "$MAX_SEND_CHARS")"

    # If empty, just delete it
    if [[ -z "${msg// }" ]]; then
      rm -f "$f" || true
      continue
    fi

    # Post; delete only on success. If ntfy returns non-2xx, curl exits non-zero due to -f.
    if post "$msg"; then
      rm -f "$f" || true
    else
      # Don't spin on failures; leave file for next tick.
      echo "[$(ts)] failed to post; keeping for retry: $f" >&2
    fi
  done

  sleep "$POLL_SECS"
done
