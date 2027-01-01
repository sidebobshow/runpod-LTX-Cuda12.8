#!/usr/bin/env bash
set -euo pipefail

# comfyui-ntfy-log-watcher-runmeta.sh
#
# Sends ntfy for:
# - boot/ready (rate-limited)
# - errors (rate-limited)
# - run completion: when "Prompt executed in X seconds" appears
#   -> if /workspace/runpod-slim/output/.runmeta.txt exists and is non-empty:
#        - read it
#        - delete it
#        - send ntfy: "<runmeta> | Seconds: X"
#        - append to /workspace/logs/run-times.log:
#            <workflow>|<GPU>|<frames>|<seconds>|<additional>
#     else:
#        - NO ntfy (per your request)
#        - append fallback line to /workspace/logs/run-times.log:
#            unknown|<GPU>||<seconds>|
#
# Expected runmeta format (single line):
#   Video-LTX-High-res | Frames=210 | Batch 4 of 7
#
# Notes:
# - We do NOT use Brekel ETA lines anymore.
# - We do NOT require timestamps or workflow names in /tmp/comfyui.log.
# - We only notify on completion if .runmeta.txt exists.

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="${LOG_FILE:-/tmp/comfyui.log}"
MAX_SEND_CHARS="${MAX_SEND_CHARS:-400}"
READY_COOLDOWN_SECS="${READY_COOLDOWN_SECS:-300}"
ERROR_COOLDOWN_SECS="${ERROR_COOLDOWN_SECS:-30}"
DONE_COOLDOWN_SECS="${DONE_COOLDOWN_SECS:-5}"

RUNMETA_FILE="${RUNMETA_FILE:-/workspace/runpod-slim/output/.runmeta.txt}"
OUT_LOG="${OUT_LOG:-/workspace/logs/run-times.log}"

mkdir -p "$(dirname "$OUT_LOG")"
mkdir -p "$(dirname "$RUNMETA_FILE")" 2>/dev/null || true

post() {
  local msg="$1"
  command -v curl >/dev/null 2>&1 || return 0
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

strip_ansi() { sed -r 's/\x1B\[[0-9;]*[mK]//g'; }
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
  local which="$1" now; now="$(now_s)"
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

DONE_REGEX='Prompt executed in ([0-9]+(\.[0-9]+)?) seconds'

# GPU name (captured once)
gpu_name="CPU"
if command -v nvidia-smi >/dev/null 2>&1; then
  gpu_name="$(nvidia-smi --query-gpu=name --format=csv,noheader | head -n 1 | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
fi

# Parse runmeta line into:
# - workflow (before first '|')
# - frames (from "Frames=...")
# - additional (everything after the 2nd '|', joined back)
parse_runmeta() {
  local s="$1"

  # normalize whitespace
  s="$(echo "$s" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"

  local workflow frames additional rest
  workflow="$(echo "$s" | awk -F'|' '{print $1}' | sed 's/[[:space:]]*$//; s/^[[:space:]]*//')"

  # Extract Frames=NUMBER if present
  frames="$(echo "$s" | sed -nE 's/.*[Ff]rames[[:space:]]*=[[:space:]]*([0-9]+).*/\1/p')"

  # Everything after the second '|' (if present) becomes "additional"
  # Example: "Workflow | Frames=210 | Batch 4 of 7" -> "Batch 4 of 7"
  rest="$(echo "$s" | awk -F'|' 'NF>=3{ $1=""; $2=""; sub(/^[[:space:]]*\|[[:space:]]*\|[[:space:]]*/,""); print }' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  additional="$rest"

  echo "$workflow" "$frames" "$additional"
}

# ensure log file exists so tail -F can follow it if created later
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
touch "$LOG_FILE" 2>/dev/null || true

post "[comfyui] log watcher started (boot+errors+runmeta-done)"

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

  # DONE
  if echo "$line" | grep -Eq "$DONE_REGEX"; then
    if can_send "$last_done" "$DONE_COOLDOWN_SECS"; then
      set_last done

      secs="$(echo "$line" | sed -En "s/.*Prompt executed in ([0-9]+(\.[0-9]+)?) seconds.*/\1/p")"
      [[ -z "$secs" ]] && secs="unknown"

      if [[ -s "$RUNMETA_FILE" ]]; then
        # Read + delete (consume semantics)
        runmeta="$(head -n 1 "$RUNMETA_FILE" | tr -d '\r')"
        rm -f "$RUNMETA_FILE" 2>/dev/null || true

        # Parse runmeta -> workflow frames additional
        read -r wf frames additional < <(parse_runmeta "$runmeta")

        # NTFY message (only when file exists)
        # Keep it short-ish but include your meta + seconds
        msg="${runmeta} | Seconds=${secs}"
        post "$(echo "$msg" | head -c 3000)"

        # Append structured log
        # workflow|GPU|frames|seconds|additional
        echo "${wf}|${gpu_name}|${frames}|${secs}|${additional}" >> "$OUT_LOG"
      else
        # No runmeta: no ntfy. Still log fallback.
        echo "unknown|${gpu_name}||${secs}|" >> "$OUT_LOG"
      fi
    fi
    continue
  fi
done
