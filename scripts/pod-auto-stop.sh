#!/usr/bin/env bash
set -euo pipefail

# pod-auto-stop.sh
#
# Stops the CURRENT pod after AUTO_STOP_TIMEOUT minutes of no writes to /tmp/comfyui.log.
#
# Runtime override file (persistent):
#   /workspace/runpod-slim/output/.auto-stop-mins.txt
#
# Stop-now trigger (persistent output volume, but consumed):
#   /workspace/runpod-slim/output/.auto-stop-now.txt
# If this file exists and is non-empty, the script:
#   1) sends ntfy "stop-now requested"
#   2) waits STOP_NOW_GRACE_SECS seconds
#   3) runs workflow-backup.sh (foreground)
#   4) sends ntfy "backup complete; stopping"
#   5) enters stopping mode (sends STOP repeatedly)
#   6) deletes .auto-stop-now.txt (so it doesn't re-trigger)
#
# Notifications (ntfy):
# - 2 minutes remaining
# - 1 minute remaining
# - when stop is triggered
#
# Before stopping:
# - archives /tmp/comfyui.log to /workspace/logs/ with timestamped name + snapshot

AUTO_STOP_TIMEOUT="${AUTO_STOP_TIMEOUT:-20}"   # minutes (boot default)
CHECK_EVERY_SECS="${CHECK_EVERY_SECS:-10}"
LOG="${LOG:-/tmp/comfyui.log}"

TIMEOUT_FILE="${TIMEOUT_FILE:-/workspace/runpod-slim/output/.auto-stop-mins.txt}"
STOP_NOW_FILE="${STOP_NOW_FILE:-/workspace/runpod-slim/output/.auto-stop-now.txt}"
STOP_NOW_GRACE_SECS="${STOP_NOW_GRACE_SECS:-20}"

LOG_DIR="/workspace/logs"
LOG_FILE="${LOG_DIR}/auto-stop.log"

: "${RUNPOD_POD_ID:?RUNPOD_POD_ID is not set}"
: "${RUNPOD_AUTO_STOP_API_KEY:?RUNPOD_AUTO_STOP_API_KEY is not set}"

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"

mkdir -p "$LOG_DIR"
mkdir -p "$(dirname "$TIMEOUT_FILE")" || true
mkdir -p "$(dirname "$STOP_NOW_FILE")" || true

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }
ts_file() { date -u "+%Y%m%d-%H%M%SZ"; }
log() { echo "[$(ts)] $*" | tee -a "$LOG_FILE"; }

have_cmd() { command -v "$1" >/dev/null 2>&1; }

ntfy_post() {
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
current_timeout_mins=""
idle_secs=0

sanitize_mins() {
  local v="$1"
  v="$(echo "$v" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  [[ "$v" =~ ^[0-9]+$ ]] || { echo ""; return 0; }
  local n="$v"
  (( n < 1 )) && n=1
  (( n > 720 )) && n=720
  echo "$n"
}

refresh_timeout() {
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
echo "$(sanitize_mins "$AUTO_STOP_TIMEOUT" || true)" > "$TIMEOUT_FILE" 2>/dev/null || true
log "boot: wrote timeout file from env: AUTO_STOP_TIMEOUT=${AUTO_STOP_TIMEOUT} -> ${TIMEOUT_FILE}"

# flags for current idle spell
n2_logged=0
n1_logged=0
stop_notified=0

stopping=0
stop_ticks=0

# reset flags only on real log writes
last_mod_prev=""

refresh_timeout
log "auto-stop started: check_every=${CHECK_EVERY_SECS}s watching=${LOG} pod=${RUNPOD_POD_ID} stop_now_file=${STOP_NOW_FILE}"

while true; do
  refresh_timeout

  # ---- STOP-NOW trigger (checked first) ----
  if [[ -s "$STOP_NOW_FILE" && $stopping -eq 0 ]]; then
    # read message (optional) and consume the trigger early to avoid double-trigger
    stop_note="$(head -n 1 "$STOP_NOW_FILE" 2>/dev/null || true)"
    rm -f "$STOP_NOW_FILE" 2>/dev/null || true

    log "stop-now trigger detected. note='${stop_note}'"
    ntfy_post "Stop-now requested. Waiting ${STOP_NOW_GRACE_SECS}s, backing up workflows, then stopping."

    sleep "$STOP_NOW_GRACE_SECS"

    # Backup (foreground)
    if [[ -x /usr/local/bin/workflow-backup.sh ]]; then
      log "stop-now: running workflow-backup.sh"
      /usr/local/bin/workflow-backup.sh || log "stop-now: workflow-backup.sh returned non-zero (continuing)"
    else
      log "stop-now: /usr/local/bin/workflow-backup.sh not found/executable (skipping)"
    fi

    ntfy_post "Backup step finished. Stopping pod now."
    log "stop-now: entering stopping mode"
    stopping=1
    stop_ticks=0
  fi

  # If log missing or empty, do NOT stop the pod (unless stop-now already triggered).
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

  # Reset flags ONLY when log mtime changes
  if [[ -z "$last_mod_prev" ]]; then
    last_mod_prev="$last_mod"
  elif [[ "$last_mod" != "$last_mod_prev" ]]; then
    last_mod_prev="$last_mod"
    n2_logged=0
    n1_logged=0
    stop_notified=0
    if (( stopping == 1 )); then
      log "activity detected (log modified). leaving stopping mode."
      stopping=0
      stop_ticks=0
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
      stop_ticks=0
    fi
  fi

  if (( stopping == 1 )); then
    stop_ticks=$((stop_ticks+1))
    log "post-threshold: tick=${stop_ticks} attempting STOP..."
    stop_once
    log "post-threshold: tick=${stop_ticks} STOP sent; if pod stops, logging will end here."
  fi

  sleep "$CHECK_EVERY_SECS"
done
