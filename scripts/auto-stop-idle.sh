#!/usr/bin/env bash
set -euo pipefail

IDLE_MINS=60
CHECK_EVERY_SECS=60
LOG="/tmp/comfyui.log"

: "${RUNPOD_POD_ID:?RUNPOD_POD_ID is not set}"
: "${RUNPOD_AUTO_STOP_API_KEY:?RUNPOD_AUTO_STOP_API_KEY is not set}"

idle_secs=$(( IDLE_MINS * 60 ))

while true; do
  # If log missing or empty, do NOT stop the pod.
  if [[ ! -s "$LOG" ]]; then
    echo "[auto-stop] waiting: $LOG missing/empty (will not stop)"
    sleep "$CHECK_EVERY_SECS"
    continue
  fi

  last_mod="$(stat -c %Y "$LOG")"
  now="$(date +%s)"
  idle_for=$(( now - last_mod ))
  remaining=$(( idle_secs - idle_for ))
  (( remaining < 0 )) && remaining=0

  echo "[auto-stop] idle_for=${idle_for}s remaining=${remaining}s"

  if (( idle_for >= idle_secs )); then
    echo "[auto-stop] threshold reached; stopping pod ${RUNPOD_POD_ID}"
    curl -sS -X POST \
      -H "Authorization: Bearer $RUNPOD_AUTO_STOP_API_KEY" \
      -H "Content-Type: application/json" \
      -d '{"action":"stop"}' \
      "https://api.runpod.io/v2/pods/${RUNPOD_POD_ID}/action" >/dev/null
    exit 0
  fi

  sleep "$CHECK_EVERY_SECS"
done
