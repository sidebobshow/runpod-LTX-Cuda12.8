#!/usr/bin/env bash
set -euo pipefail

# comfyui-ntfy-log-watcher-brekel.sh
#
# Sends ntfy for:
# - boot/ready (rate-limited)
# - errors (rate-limited)
# - run completion: pairs Brekel ETA line with "Prompt executed..."
#
# Brekel marker example:
#   [Brekel Queue ETA] Video LTX (High res): 3m 53s (...) | queue finished, 1 runs in 3m 53s
# We extract workflow name as: "Video LTX (High res)"
#
# High-res timing output:
#   /workspace/logs/gpu-timings-high-res.txt
# Format:
#   GPU_NAME|SECONDS

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="${LOG_FILE:-/tmp/comfyui.log}"
MAX_SEND_CHARS="${MAX_SEND_CHARS:-400}"
READY_COOLDOWN_SECS="${READY_COOLDOWN_SECS:-300}"
ERROR_COOLDOWN_SECS="${ERROR_COOLDOWN_SECS:-30}"
DONE_COOLDOWN_SECS="${DONE_COOLDOWN_SECS:-5}"

# Exact workflow name to record (matches Brekel extracted name)
HIGH_RES_WORKFLOW_NAME="Video LTX (High res)"

TIMINGS_FILE="${TIMINGS_FILE:-/workspace/logs/gpu-timings-high-res.txt}"
mkdir -p "$(dirname "$TIMINGS_FILE")"

post() {
  local msg="$1"
  command -v curl >/dev/null 2>&1 || return 0
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

strip_ansi() {
  sed -r 's/\x1B\[[0-9;]*[mK]//g'
}

now_s() { date +%s; }

# cooldown helper
last_ready=0
last_error=0
last_done=0

can_send() {
  local last="$1" cd="$2"
  local now; now="$(now_s)"
  (( now - last >= cd ))
}

set_last() {
  local which="$1"
  local now; now="$(now_s)"
  case "$which" in
    ready) last_ready="$now" ;;
    error) last_error="$now" ;;
    done)  last_done="$now" ;;
  esac
}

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

# Brekel line: capture workflow name between "] " and ":".
# Example: "[Brekel Queue ETA] Video LTX (High res): 3m 53s ..."
BREKEL_REGEX='^\[Brekel Queue ETA\][[:space:]]+([^:]+):'

DONE_REGEX='Prompt executed in ([0-9]+(\.[0-9]+)?) seconds'

# state: last seen workflow name from Brekel
last_workflow_name="unknown"

gpu_name="CPU"
if command -v nvidia-smi >/dev/null 2>&1; then
  gpu_name="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n 1 | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
fi

mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
touch "$LOG_FILE" 2>/dev/null || true

post "[comfyui] log watcher started (brekel+done)"

tail -n 0 -F "$LOG_FILE" | strip_ansi | while IFS= read -r line; do
  [[ -z "${line// }" ]] && continue

  # READY
  for re in "${READY_REGEXES[@]}"; do
    if echo "$line" | grep -Eq "$re"; then
      if can_send "$last_ready" "$READY_COOLDOWN_SECS"; then
        set_last ready
        post "$(echo "$line" | head -c "$MAX_SEND_CHARS")"
      fi
      continue 2
    fi
  done

  # ERROR
  for re in "${ERROR_REGEXES[@]}"; do
    if echo "$line" | grep -Eq "$re"; then
      if can_send "$last_error" "$ERROR_COOLDOWN_SECS"; then
        set_last error
        post "$(echo "$line" | head -c "$MAX_SEND_CHARS")"
      fi
      continue 2
    fi
  done

  # BREKEL marker -> set workflow name
  if echo "$line" | grep -Eq "$BREKEL_REGEX"; then
    wf="$(echo "$line" | sed -nE "s/${BREKEL_REGEX}/\1/p")"
    if [[ -n "$wf" ]]; then
      last_workflow_name="$wf"
    fi
    continue
  fi

  # DONE
  if echo "$line" | grep -Eq "$DONE_REGEX"; then
    if can_send "$last_done" "$DONE_COOLDOWN_SECS"; then
      set_last done
      secs="$(echo "$line" | sed -En "s/.*Prompt executed in ([0-9]+(\.[0-9]+)?) seconds.*/\1/p")"
      [[ -z "$secs" ]] && secs="unknown"

      post "Run complete: ${last_workflow_name} | ${secs}s"

      # record timing only for high res
      if [[ "$last_workflow_name" == "$HIGH_RES_WORKFLOW_NAME" && "$secs" != "unknown" ]]; then
        echo "${gpu_name}|${secs}" >> "$TIMINGS_FILE"
      fi

      last_workflow_name="unknown"
    fi
    continue
  fi
done
