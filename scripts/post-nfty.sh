#!/usr/bin/env bash
set -euo pipefail

# watch-ntfy-file.sh
# Watches /workspace/runpod-slim/output/.nfty.txt for changes.
# When it changes, posts the file contents to https://ntfy.sh/<topic>
# AND then deletes the file (so it behaves like a one-shot queue).
#
# Requirements: bash, curl
#
# Env vars:
#   NTFY_TOPIC   (default: runpodservertimer)
#   WATCH_FILE   (default: /workspace/runpod-slim/output/.nfty.txt)
#   POLL_SECS    (default: 10)

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
WATCH_FILE="${WATCH_FILE:-/workspace/runpod-slim/output/.nfty.txt}"
POLL_SECS="${POLL_SECS:-10}"

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }

post() {
  local msg="$1"
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1
}

mkdir -p "$(dirname "$WATCH_FILE")"

# Optional: announce watcher
curl -fsS -m 5 -d "[$(ts)] ntfy watcher started: ${WATCH_FILE}" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true

last_mtime=""

while true; do
  if [[ -f "$WATCH_FILE" ]]; then
    # mtime changes when file is rewritten; if stat fails, just attempt send anyway
    mtime="$(stat -c %Y "$WATCH_FILE" 2>/dev/null || echo "")"

    if [[ "$mtime" != "$last_mtime" ]]; then
      last_mtime="$mtime"

      if [[ -s "$WATCH_FILE" ]]; then
        # Read content
        msg="$(tr -d '\r' < "$WATCH_FILE" | head -c 3500)"

        # Post; only delete if post succeeded
        if post "$msg"; then
          rm -f "$WATCH_FILE"
          last_mtime=""  # reset since file is gone
        else
          # keep file so we can retry next poll
          echo "[$(ts)] ntfy send failed; keeping file for retry: $WATCH_FILE" >&2
        fi
      else
        # empty file: delete it to avoid churn
        rm -f "$WATCH_FILE" || true
        last_mtime=""
      fi
    fi
  else
    last_mtime=""
  fi

  sleep "$POLL_SECS"
done
