#!/usr/bin/env bash
set -euo pipefail

# auto-stop-idle.sh
#
# Stops the CURRENT pod after IDLE_MINS of no writes to /tmp/comfyui.log.
# Logs milestones + heartbeats to /workspace/logs/auto-stop.log.
#
# Behavior:
# - Idle threshold: 30 minutes
# - Milestones: 10m, 20m, 30m
# - Heartbeat: every minute
# - After threshold: sends STOP request every minute until the container is killed
#   (if stop fails, you’ll see it; if stop succeeds, logging ends because the pod stops)

IDLE_MINS=30
CHECK_EVERY_SECS=60
LOG="/tmp/comfyui.log"

LOG_DIR="/workspace/logs"
LOG_FILE="${LOG_DIR}/auto-stop.log"

: "${RUNPOD_POD_ID:?RUNPOD_POD_ID is not set}"
: "${RUNPOD_AUTO_STOP_API_KEY:?RUNPOD_AUTO_STOP_API_KEY is not set}"

mkdir -p "$LOG_DIR"

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }

log() {
  echo "[$(ts)] $*" | tee -a "$LOG_FILE"
}

idle_secs=$(( IDLE_MINS * 60 ))

# Milestone flags for the current idle spell
m10_logged=0
m20_logged=0
m30_logged=0

log "auto-stop started: idle=${IDLE_MINS}m check_every=${CHECK_EVERY_SECS}s watching=${LOG} log_file=${LOG_FILE} pod=${RUNPOD_POD_ID}"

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

  # If activity happened, reset milestone flags and stopping mode.
  if (( idle_for < 60 )); then
    m10_logged=0
    m20_logged=0
    m30_logged=0
    if (( stopping == 1 )); then
      log "activity detected (idle reset). leaving stopping mode."
      stopping=0
      stop_minutes=0
    fi
  fi

  # Milestones
  if (( idle_for >= 600 && m10_logged == 0 )); then
    log "milestone: idle >= 10m (idle_for=${idle_for}s remaining=${remaining}s)"
    m10_logged=1
  fi
  if (( idle_for >= 1200 && m20_logged == 0 )); then
    log "milestone: idle >= 20m (idle_for=${idle_for}s remaining=${remaining}s)"
    m20_logged=1
  fi
  if (( idle_for >= 1800 && m30_logged == 0 )); then
    log "milestone: idle >= 30m (idle_for=${idle_for}s remaining=${remaining}s)"
    m30_logged=1
  fi

  # Heartbeat (always, once per minute)
  log "heartbeat: idle_for=${idle_for}s remaining=${remaining}s stopping=${stopping}"

  # Threshold reached: start stopping mode
  if (( idle_for >= idle_secs )); then
    if (( stopping == 0 )); then
      log "threshold reached: entering stopping mode (will attempt STOP every minute)"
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
