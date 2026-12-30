#!/usr/bin/env bash
set -euo pipefail

# comfyui-ntfy-log-watcher.sh
#
# Watches /tmp/comfyui.log and sends ntfy for:
# - boot/ready signals (rate-limited)
# - errors (rate-limited)
# - end-of-run: "Prompt executed in X seconds"
#   -> sends an ntfy message that includes the last seen workflow marker (best-effort)
#   -> if the workflow marker matches EXACTLY the high-res workflow name, append timing to:
#        /workspace/logs/gpu-timings-high-res.txt
#
# Assumptions / best-effort:
# - We assume the log contains a line that mentions the workflow file name somewhere
#   before the "Prompt executed..." line. You said the exact name is:
#     "Video LTX (High res).json"
# - If no workflow marker was seen since the last run, we still send an end-of-run
#   message with workflow="unknown".
#
# Env vars:
#   NTFY_TOPIC   (default: runpodservertimer)
#   LOG_FILE     (default: /tmp/comfyui.log)
#   MAX_SEND_CHARS (default: 400)
#   READY_COOLDOWN_SECS (default: 300)
#   ERROR_COOLDOWN_SECS (default: 30)
#   DONE_COOLDOWN_SECS  (default: 5)
#   TIMINGS_FILE (default: /workspace/logs/gpu-timings-high-res.txt)

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="${LOG_FILE:-/tmp/comfyui.log}"
MAX_SEND_CHARS="${MAX_SEND_CHARS:-400}"
READY_COOLDOWN_SECS="${READY_COOLDOWN_SECS:-300}"
ERROR_COOLDOWN_SECS="${ERROR_COOLDOWN_SECS:-30}"
DONE_COOLDOWN_SECS="${DONE_COOLDOWN_SECS:-5}"

# High-res workflow file name (exact match requirement)
HIGH_RES_WORKFLOW_JSON="Video LTX (High res).json"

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
  # args: last_ts cooldown
  local last="$1" cd="$2"
  local now; now="$(now_s)"
  (( now - last >= cd ))
}

set_last() {
  # bash can't pass-by-ref cleanly; use case statements for the 3 counters
  # usage: set_last ready|error|done
  local which="$1"
  local now; now="$(now_s)"
  case "$which" in
    ready) last_ready="$now" ;;
    error) last_error="$now" ;;
    done)  last_done="$now" ;;
  esac
}

# --- patterns ---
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

# End-of-run
DONE_REGEX='Prompt executed in ([0-9]+(\.[0-9]+)?) seconds'

# Workflow marker (best-effort): any log line mentioning a .json
WORKFLOW_MARKER_REGEX='[^[:space:]]+\.json'

# state: last workflow marker we saw before the next DONE
last_workflow_json="unknown"

# GPU name for timing file (queried once)
gpu_name="CPU"
if command -v nvidia-smi >/dev/null 2>&1; then
  gpu_name="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n 1 | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
fi

# ensure log file exists so tail -F can follow it if created later
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
touch "$LOG_FILE" 2>/dev/null || true

post "[comfyui] log watcher started (boot+errors+done)"

tail -n 0 -F "$LOG_FILE" | strip_ansi | while IFS= read -r line; do
  [[ -z "${line// }" ]] && continue

  # Capture workflow marker if present
  # (best-effort: grabs the first token ending in .json)
  if echo "$line" | grep -Eq "$WORKFLOW_MARKER_REGEX"; then
    wf="$(echo "$line" | grep -Eo "$WORKFLOW_MARKER_REGEX" | head -n 1 || true)"
    if [[ -n "${wf}" ]]; then
      last_workflow_json="$wf"
    fi
  fi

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

  # DONE (end-of-run)
  if echo "$line" | grep -Eq "$DONE_REGEX"; then
    if can_send "$last_done" "$DONE_COOLDOWN_SECS"; then
      set_last done

      # Extract seconds
      secs="$(echo "$line" | sed -En "s/.*Prompt executed in ([0-9]+(\.[0-9]+)?) seconds.*/\1/p")"
      [[ -z "$secs" ]] && secs="unknown"

      # Notify with workflow name (best-effort)
      post "Run complete: workflow=${last_workflow_json} seconds=${secs}"

      # Save timing ONLY for the high-res workflow JSON
      if [[ "$last_workflow_json" == "$HIGH_RES_WORKFLOW_JSON" ]]; then
        echo "${gpu_name}|${secs}" >> "$TIMINGS_FILE"
      fi

      # reset workflow marker for next run
      last_workflow_json="unknown"
    fi
    continue
  fi

done
