#!/usr/bin/env bash
set -euo pipefail

# auto-stop-idle.sh
#
# Stops the CURRENT pod after AUTO_STOP_TIMEOUT minutes of no writes to /tmp/comfyui.log.
# Logs milestones + heartbeats to /workspace/logs/auto-stop.log.
#
# Notifications (ntfy):
# - 5 minutes remaining
# - 1 minute remaining
# - when stop is triggered
#
# Notes:
# - Requires RUNPOD_POD_ID and RUNPOD_AUTO_STOP_API_KEY env vars (as before).
# - Attempts to use pod metadata env vars if present (RUNPOD_POD_TYPE, etc.)
# - If ntfy isn't available, it logs a warning and continues.

AUTO_STOP_TIMEOUT="${AUTO_STOP_TIMEOUT:-20}"  # minutes
CHECK_EVERY_SECS="${CHECK_EVERY_SECS:-60}"
LOG="${LOG:-/tmp/comfyui.log}"

LOG_DIR="/workspace/logs"
LOG_FILE="${LOG_DIR}/auto-stop.log"

: "${RUNPOD_POD_ID:?RUNPOD_POD_ID is not set}"
: "${RUNPOD_AUTO_STOP_API_KEY:?RUNPOD_AUTO_STOP_API_KEY is not set}"

mkdir -p "$LOG_DIR"

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }
ts_file() { date -u "+%Y%m%d-%H%M%SZ"; }

log() {
  echo "[$(ts)] $*" | tee -a "$LOG_FILE"
}

idle_secs=$(( AUTO_STOP_TIMEOUT * 60 ))

# Notification flags for the current idle spell
n5_logged=0
n1_logged=0
stop_notified=0

ntfy_topic="runpodservertimer"

have_cmd() { command -v "$1" >/dev/null 2>&1; }

ntfy_post() {
  # Best effort; never fail the script if notifications fail.
  local msg="${1:-}"
  if ! have_cmd curl; then
    log "ntfy: curl not found; cannot notify"
    return 0
  fi
  # ntfy.sh accepts POST body; topic is the path.
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${ntfy_topic}" >/dev/null 2>&1 || {
    log "ntfy: failed to send notification (continuing)"
    return 0
  }
}

write_snapshot() {
  # Write a snapshot block to stdout (caller appends to a file)
  echo "---- snapshot $(ts) ----"
  echo "pod_id=${RUNPOD_POD_ID}"
  echo "pod_type=${RUNPOD_POD_TYPE:-unknown}"
  echo "host=$(hostname || true)"
  echo "uptime=$(uptime || true)"
  echo
  echo "[mem]"
  free -h 2>/dev/null || true
  echo
  echo "[cpu]"
  if have_cmd top; then
    top -b -n 1 | head -n 30 || true
  else
    ps -eo pid,ppid,cmd,%mem,%cpu --sort=-%cpu | head -n 25 2>/dev/null || true
  fi
  echo
  echo "[gpu]"
  if have_cmd nvidia-smi; then
    nvidia-smi || true
  else
    echo "nvidia-smi not found"
  fi
  echo "---- end snapshot ----"
}

archive_comfyui_log_once() {
  # Copy the watched log to /workspace/logs with a timestamped name + snapshot appended.
  # Best effort; never fail the stop sequence if copy fails.
  local src="$LOG"
  if [[ ! -s "$src" ]]; then
    log "archive: ${src} missing/empty; skipping archive"
    return 0
  fi

  local out="${LOG_DIR}/comfyui-${RUNPOD_POD_ID}-$(ts_file).log"
  {
    echo "archived_from=${src}"
    echo "archived_at=$(ts)"
    echo
    cat "$src" 2>/dev/null || true
    echo
    write_snapshot
  } > "$out" 2>/dev/null || {
    log "archive: failed to write ${out} (continuing)"
    return 0
  }

  log "archive: saved ${out}"
}

stop_once() {
  # Send stop request and log HTTP code + short body excerpt
  local resp code body
  resp="$(curl -sS -w "\n__HTTP_CODE__=%{http_code}\n" -X POST \
    -H "Authorization: Bearer $RUNPOD_AUTO_STOP_API_KEY" \
    -H "Content-Type: application/json" \
    -d '{"action":"stop"}' \
    "https://api.runpod.io/v2/pods/${RUNPOD_POD_ID}/action" || true)"

  code="$(printf "%s" "$resp" | sed -n 's/^__HTTP_CODE__=\(.*\)$/\1/p' | tail -n 1)"
  body="$(printf "%s" "$resp" | sed '/^__HTTP_CODE__=/d')"

  log "STOP attempt: http_code=${code:-unknown}"
  if [[ -n "$body" ]]; then
    log "STOP response (first 300 chars): $(printf "%s" "$body" | head -c 300 | tr '\n' ' ')"
  fi
}

log "auto-stop started: idle=${AUTO_STOP_TIMEOUT}m check_every=${CHECK_EVERY_SECS}s watching=${LOG} log_file=${LOG_FILE} pod=${RUNPOD_POD_ID}"

# When we cross the threshold, we enter "stopping mode" and keep trying.
stopping=0
stop_minutes=0

while true; do
  # If log missing or empty, do NOT stop the pod.
  if [[ ! -s "$LOG" ]]; then
    log "waiting: ${LOG} missing/empty (will not stop)"
    sleep "$CHECK_EVERY_SECS"
    continue
  fi

  last_mod="$(stat -c %Y "$LOG")"
  now="$(date +%s)"
  idle_for=$(( now - last_mod ))
  remaining=$(( idle_secs - idle_for ))
  (( remaining < 0 )) && remaining=0

  # If activity happened, reset notification flags and stopping mode.
  if (( idle_for < 60 )); then
    n5_logged=0
    n1_logged=0
    stop_notified=0
    if (( stopping == 1 )); then
      log "activity detected (idle reset). leaving stopping mode."
      stopping=0
      stop_minutes=0
    fi
  fi

  # Notify at 5 minutes remaining (once per idle spell)
  if (( remaining <= 300 && remaining > 60 && n5_logged == 0 )); then
    log "notify: autostop in ~5 minutes (remaining=${remaining}s)"
    ntfy_post "Runpod pod ${RUNPOD_POD_ID}: auto-stop in ~5 minutes (idle timeout ${AUTO_STOP_TIMEOUT}m)."
    n5_logged=1
  fi

  # Notify at 1 minute remaining
  if (( remaining <= 60 && remaining > 0 && n1_logged == 0 )); then
    log "notify: autostop in ~1 minute (remaining=${remaining}s)"
    ntfy_post "Runpod pod ${RUNPOD_POD_ID}: auto-stop in ~1 minute."
    n1_logged=1
  fi

  # Heartbeat (always, once per minute)
  log "heartbeat: idle_for=${idle_for}s remaining=${remaining}s stopping=${stopping}"

  # Threshold reached: start stopping mode
  if (( idle_for >= idle_secs )); then
    if (( stopping == 0 )); then
      log "threshold reached: entering stopping mode (will attempt STOP every minute)"

      # One-time "stop triggered" notification + archive
      if (( stop_notified == 0 )); then
        ntfy_post "Runpod pod ${RUNPOD_POD_ID}: idle timeout reached; stopping now."
        stop_notified=1
      fi

      archive_comfyui_log_once

      stopping=1
      stop_minutes=0
    fi
  fi

  # If in stopping mode: attempt stop once per loop (once per minute)
  if (( stopping == 1 )); then
    stop_minutes=$((stop_minutes+1))
    log "post-threshold: minute=${stop_minutes} attempting STOP..."
    stop_once
    log "post-threshold: minute=${stop_minutes} STOP sent; if pod stops, logging will end here."
  fi

  sleep "$CHECK_EVERY_SECS"
done
