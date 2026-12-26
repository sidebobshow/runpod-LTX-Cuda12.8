#!/usr/bin/env bash
set -euo pipefail

# comfyui-ntfy-log-watcher-simple.sh
#
# Simplified watcher:
# - Only posts "boot/ready" signals and "errors"
# - No workflow-specific parsing
# - Tails /tmp/comfyui.log (ComfyUI's own log file, which includes timestamps)
#
# Env vars:
#   NTFY_TOPIC   (default: runpodservertimer)
#   LOG_FILE     (default: /tmp/comfyui.log)
#   MAX_SEND_CHARS (default: 400)
#   READY_COOLDOWN_SECS (default: 300)   # don't spam ready lines
#   ERROR_COOLDOWN_SECS (default: 30)    # avoid stacktrace spam

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="${LOG_FILE:-/tmp/comfyui.log}"
MAX_SEND_CHARS="${MAX_SEND_CHARS:-400}"
READY_COOLDOWN_SECS="${READY_COOLDOWN_SECS:-300}"
ERROR_COOLDOWN_SECS="${ERROR_COOLDOWN_SECS:-30}"

post() {
  local msg="$1"
  command -v curl >/dev/null 2>&1 || return 0
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

strip_ansi() {
  sed -r 's/\x1B\[[0-9;]*[mK]//g'
}

# cooldown helper
last_ready=0
last_error=0
now_s() { date +%s; }

can_send_ready() {
  local now; now="$(now_s)"
  (( now - last_ready >= READY_COOLDOWN_SECS )) && { last_ready="$now"; return 0; }
  return 1
}

can_send_error() {
  local now; now="$(now_s)"
  (( now - last_error >= ERROR_COOLDOWN_SECS )) && { last_error="$now"; return 0; }
  return 1
}

# --- patterns (edit these if needed) ---
READY_REGEXES=(
  "Starting server"
  "To see the GUI go to:"
  "All startup tasks have been completed\\."
)

ERROR_REGEXES=(
  "\\[ERROR\\]"
  "Traceback \\(most recent call last\\):"
  "Exception:"
  "CRITICAL"
)

# ensure file exists so tail -F can follow it if created later
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
touch "$LOG_FILE" 2>/dev/null || true

post "[comfyui] log watcher started (boot+errors only)"

tail -n 0 -F "$LOG_FILE" | strip_ansi | while IFS= read -r line; do
  # skip blank lines
  [[ -z "${line// }" ]] && continue

  # READY
  for re in "${READY_REGEXES[@]}"; do
    if echo "$line" | grep -Eq "$re"; then
      if can_send_ready; then
        post "$(echo "$line" | head -c "$MAX_SEND_CHARS")"
      fi
      continue 2
    fi
  done

  # ERROR
  for re in "${ERROR_REGEXES[@]}"; do
    if echo "$line" | grep -Eq "$re"; then
      if can_send_error; then
        post "$(echo "$line" | head -c "$MAX_SEND_CHARS")"
      fi
      continue 2
    fi
  done

done
