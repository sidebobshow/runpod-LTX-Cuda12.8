#!/usr/bin/env bash
set -euo pipefail

# comfyui-ntfy-poll-watcher.sh
#
# Poll /tmp/comfyui.log every 5s, read only new lines since last loop,
# and POST matching lines to ntfy.
#
# Key idea:
#   - Keep rules (patterns) at the top so they're easy to edit.
#   - No pod id in messages.
#   - By default, we just send the matched log line itself.
#
# Env vars:
#   NTFY_TOPIC (default: runpodservertimer)
#   LOG_FILE   (default: /tmp/comfyui.log)
#   SLEEP_SECS (default: 5)
#   MAX_SEND_CHARS (default: 500)  # truncate long lines

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="${LOG_FILE:-/tmp/comfyui.log}"
SLEEP_SECS="${SLEEP_SECS:-5}"
MAX_SEND_CHARS="${MAX_SEND_CHARS:-500}"

# ==============================================================================
# RULES (edit here)
#
# Each rule is:  NAME | REGEX | MODE
#   NAME: label used only for local debugging (not sent)
#   REGEX: grep -E regex
#   MODE:
#     - "line"  => send the matching line
#     - "next"  => when REGEX matches, also send the *next* line (useful for pairs)
#
# Notes:
#   - Keep regexes simple.
#   - Add/remove rules freely.
# ==============================================================================

RULES=(
  # ComfyUI ready / started
  "COMFY_READY|Starting server|line"
  "COMFY_READY_URL|To see the GUI go to: http://|line"
  "COMFY_MANAGER_READY|All startup tasks have been completed\\.|line"

  # LTX: end-of-loading marker (pair)
  "LTX_LOAD_START|Requested to load LTXAV|line"
  "LTX_LOAD_DONE|Requested to load LTXAV|next"   # sends the next line too (usually 'loaded completely; ...')

  # Run complete
  "RUN_DONE|Prompt executed in .* seconds|line"

  # Errors
  "ERROR|\\[ERROR\\]|line"
)

# ==============================================================================
# Nuts and bolts (don’t edit unless you need to)
# ==============================================================================

post() {
  local msg="$1"
  command -v curl >/dev/null 2>&1 || return 0
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

strip_ansi() {
  # Remove ANSI color codes if present
  sed -r 's/\x1B\[[0-9;]*[mK]//g'
}

# Track last read position by line count (simple + good enough).
# If file shrinks (rotation/truncate), reset.
last_lines=0

# Optional: wait for log file to appear
while [[ ! -f "$LOG_FILE" ]]; do
  sleep "$SLEEP_SECS"
done

while true; do
  # If log got truncated/rotated, reset.
  total_lines="$(wc -l < "$LOG_FILE" 2>/dev/null || echo 0)"
  if (( total_lines < last_lines )); then
    last_lines=0
  fi

  # Read new lines only
  if (( total_lines > last_lines )); then
    # sed range: (last_lines+1) .. end
    start=$((last_lines + 1))

    # Read the new block once
    mapfile -t new_block < <(sed -n "${start},\$p" "$LOG_FILE" | strip_ansi)

    # Update checkpoint *before* posting (so we don't re-send if curl hangs)
    last_lines="$total_lines"

    # Scan line-by-line with access to "next line"
    for ((i=0; i<${#new_block[@]}; i++)); do
      line="${new_block[$i]}"

      # skip empties
      [[ -z "${line// }" ]] && continue

      for rule in "${RULES[@]}"; do
        IFS='|' read -r rname rregex rmode <<< "$rule"

        if echo "$line" | grep -Eq "$rregex"; then
          # send the line itself (truncated)
          if [[ "$rmode" == "line" || "$rmode" == "next" ]]; then
            post "$(echo "$line" | head -c "$MAX_SEND_CHARS")"
          fi

          # optionally also send the next line
          if [[ "$rmode" == "next" ]]; then
            if (( i + 1 < ${#new_block[@]} )); then
              nxt="${new_block[$((i+1))]}"
              [[ -n "${nxt// }" ]] && post "$(echo "$nxt" | head -c "$MAX_SEND_CHARS")"
            fi
          fi

          # stop after first matching rule for this line (prevents double-send)
          break
        fi
      done
    done
  fi

  sleep "$SLEEP_SECS"
done
