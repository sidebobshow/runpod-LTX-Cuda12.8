#!/usr/bin/env bash
set -euo pipefail

# auto-stop-idle.sh
#
# Stops the CURRENT pod after AUTO_STOP_TIMEOUT minutes of no writes to /tmp/comfyui.log.
# Logs milestones + heartbeats to /workspace/logs/auto-stop.log.
#
# Runtime override file (persistent):
#   /workspace/runpod-slim/output/.auto-stop-mins.txt
#
# Boot behavior (IMPORTANT):
# - Because the output folder is on persistent storage, we intentionally OVERWRITE
#   the timeout file at boot with AUTO_STOP_TIMEOUT (env var) so each new pod/session
#   starts with the Deploy-form value.
#
# While running:
# - Each loop re-reads the timeout file so you can change it live from ComfyUI by
#   writing a new integer (minutes) to .auto-stop-mins.txt.
#
# Notifications (ntfy):
# - 5 minutes remaining
# - 1 minute remaining
# - when stop is triggered
#
# Before stopping:
# - archives /tmp/comfyui.log to /workspace/logs/ with timestamped name + snapshot

AUTO_STOP_TIMEOUT="${AUTO_STOP_TIMEOUT:-20}"  # minutes (boot default)
CHECK_EVERY_SECS="${CHECK_EVERY_SECS:-10}"    # you requested 10s default
LOG="${LOG:-/tmp/comfyui.log}"

# runtime override file (you requested output folder so ComfyUI nodes can edit it)
TIMEOUT_FILE="${TIMEOUT_FILE:-/workspace/runpod-slim/output/.auto-stop-mins.txt}"

LOG_DIR="/workspace/logs"
LOG_FILE="${LOG_DIR}/auto-stop.log"

: "${RUNPOD_POD_ID:?RUNPOD_POD_ID is not set}"
: "${RUNPOD_AUTO_STOP_API_KEY:?RUNPOD_AUTO_STOP_API_KEY is not set}"

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"

mkdir -p "$LOG_DIR"
mkdir -p "$(dirname "$TIMEOUT_FILE")" || true

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }
ts_file() { date -u "+%Y%m%d-%H%M%SZ"; }

log() { echo "[$(ts)] $*" | tee -a "$LOG_FILE"; }

have_cmd() { command -v "$1" >/dev/null 2>&1; }

ntfy_post() {
  # Best effort; never fail the script if notifications fail.
  local msg="${1:-}"
  if ! have_cmd curl; then
    log "ntfy: curl not found; cannot notify"
    return 0
  fi
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || {
    log "ntfy: failed to send notification (continuing)"
    return 0
  }
}

# ---- timeout refresh (runtime override) ----
current_timeout_mins=""   # cached effective timeout
idle_secs=0               # cached effective timeout in seconds

sanitize_mins() {
  # prints sanitized integer minutes, or empty if invalid
  local v="$1"
  v="$(echo "$v" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  [[ "$v" =~ ^[0-9]+$ ]] || { echo ""; return 0; }

  local n="$v"
  (( n < 1 )) && n=1
  (( n > 720 )) && n=720  # 12h max; adjust if you want
  echo "$n"
}

refresh_timeout() {
  # Effective timeout comes from TIMEOUT_FILE if valid; else falls back to AUTO_STOP_TIMEOUT (boot default).
  local mins_raw=""

  if [[ -f "$TIMEOUT_FILE" ]]; then
    mins_raw="$(head -n 1 "$TIMEOUT_FILE" 2>/dev/null || true)"
    mins_raw="$(sanitize_mins "$mins_raw")"
  fi

  if [[ -z "$mins_raw" ]]; then
    mins_raw="$(sanitize_mins "$AUTO_STOP_TIMEOUT")"
  fi

  [[ -z "$mins_raw" ]] && mins_raw="20"

  if [[ "$mins_raw" != "$current_timeout_mins" ]]; then
    current_timeout_mins="$mins_raw"
    idle_secs=$(( current_timeout_mins * 60 ))
    log "timeout update: idle=${current_timeout_mins}m file=${TIMEOUT_FILE}"
  fi
}

# ---- snapshot + archive ----
write_snapshot() {
  echo "---- snapshot $(ts) ----"
  echo "pod_id=${RUNPOD_POD_ID}"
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

# ---- boot: override persistent timeout file from env var ----
# This is intentional: every new pod/session starts from the Deploy-form value.
echo "$(sanitize_mins "$AUTO_STOP_TIMEOUT" || true)" > "$TIMEOUT_FILE" 2>/dev/null || true
log "boot: wrote timeout file from env: AUTO_STOP_TIMEOUT=${AUTO_STOP_TIMEOUT} -> ${TIMEOUT_FILE}"

# flags for a single idle spell
n5_logged=0
n1_logged=0
stop_notified=0

stopping=0
stop_minutes=0

refresh_timeout

log "auto-stop started: check_every=${CHECK_EVERY_SECS}s watching=${LOG} pod=${RUNPOD_POD_ID}"

while true; do
  # refresh timeout first so runtime edits apply quickly
  refresh_timeout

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

  # If activity happened, reset flags and stopping mode.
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

  # notify at ~2 minutes remaining
  if (( remaining <= 120 && remaining > 60 && n2_logged == 0 )); then
    log "notify: autostop in ~2 minutes (remaining=${remaining}s)"
    ntfy_post "auto-stop in ~2 minutes (idle timeout ${current_timeout_mins}m)"
    n2_logged=1
  fi

  # notify at ~1 minute remaining
  if (( remaining <= 60 && remaining > 0 && n1_logged == 0 )); then
    log "notify: autostop in ~1 minute (remaining=${remaining}s)"
    ntfy_post "auto-stop in ~1 minute"
    n1_logged=1
  fi

  # heartbeat
  log "heartbeat: idle_for=${idle_for}s remaining=${remaining}s stopping=${stopping} timeout=${current_timeout_mins}m"

  # threshold reached: start stopping mode
  if (( idle_for >= idle_secs )); then
    if (( stopping == 0 )); then
      log "threshold reached: entering stopping mode (will attempt STOP every ${CHECK_EVERY_SECS}s)"

      if (( stop_notified == 0 )); then
        ntfy_post "idle timeout reached; stopping now"
        stop_notified=1
      fi

      archive_comfyui_log_once

      stopping=1
      stop_minutes=0
    fi
  fi

  if (( stopping == 1 )); then
    # stop_minutes counts loop iterations; with 10s checks this is not literal minutes.
    stop_minutes=$((stop_minutes+1))
    log "post-threshold: tick=${stop_minutes} attempting STOP..."
    stop_once
    log "post-threshold: tick=${stop_minutes} STOP sent; if pod stops, logging will end here."
  fi

  sleep "$CHECK_EVERY_SECS"
done
