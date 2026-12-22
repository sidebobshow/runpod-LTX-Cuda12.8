#!/usr/bin/env bash
set -euo pipefail

# comfyui-ntfy-log-watcher.sh
#
# Purpose:
#   Tail a ComfyUI log file and send ntfy notifications for key lifecycle events.
#
# Design goals:
#   - Easy to tweak: one clearly labeled section of "PATTERNS" with message templates
#   - Low risk of spam: each pattern has a simple cooldown (seconds)
#   - No complicated state: duplicates are acceptable; this just reduces rapid repeats
#
# Env vars:
#   NTFY_TOPIC   (default: runpodservertimer)
#   LOG_FILE     (default: /tmp/comfyui.log)
#   COMFY_URL    (default: http://127.0.0.1:8188)  # used for "ready" probe
#   READY_PROBE  (default: 1)  # 1 enables HTTP readiness notification
#   POLL_SECS    (default: 2)

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="${LOG_FILE:-/tmp/comfyui.log}"
COMFY_URL="${COMFY_URL:-http://127.0.0.1:8188}"
READY_PROBE="${READY_PROBE:-1}"
POLL_SECS="${POLL_SECS:-2}"

POD_ID="${RUNPOD_POD_ID:-unknown}"

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }

post() {
  local msg="$1"
  command -v curl >/dev/null 2>&1 || return 0
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

# --- helper: strip ANSI colors so patterns match ---
strip_ansi() {
  # Remove CSI sequences like \x1b[32m
  sed -r 's/\x1B\[[0-9;]*[mK]//g'
}

# --- helper: cooldown gating ---
# usage: can_fire "key" cooldown_seconds
declare -A LAST_SENT=()
can_fire() {
  local key="$1"
  local cd="$2"
  local now; now="$(date +%s)"
  local last="${LAST_SENT[$key]:-0}"
  if (( now - last >= cd )); then
    LAST_SENT[$key]="$now"
    return 0
  fi
  return 1
}

# ==============================================================================
# PATTERNS: what to watch, and what message to send
#
# Each rule is:
#   - key: stable identifier
#   - grep -E regex: what line(s) match
#   - cooldown: minimum seconds between notifications of this type
#   - message: what is posted to ntfy (you can include ${line} if you want)
#
# Keep rules simple and robust. You can add model-specific rules later (LTX/Qwen).
# ==============================================================================

# Rule: "Run complete" (very stable in your logs)
RULE_DONE_KEY="run_done"
RULE_DONE_REGEX='Prompt executed in .* seconds'
RULE_DONE_COOLDOWN=5
rule_done_message() {
  local line="$1"
  # send the line because it includes duration
  echo "[$(ts)] ComfyUI: run complete — ${line} (pod=${POD_ID})"
}

# Rule: "Got prompt" (run started) — optional, set cooldown high to avoid spam
RULE_GOT_KEY="got_prompt"
RULE_GOT_REGEX='got prompt'
RULE_GOT_COOLDOWN=10
rule_got_message() {
  echo "[$(ts)] ComfyUI: got prompt (pod=${POD_ID})"
}

# Rule: "Model loading started / continuing" (noisy; rate-limit heavily)
RULE_LOAD_KEY="model_loading"
RULE_LOAD_REGEX='Requested to load |Model storage policy:|VAE load device:|CLIP/text encoder model load device:'
RULE_LOAD_COOLDOWN=60
rule_load_message() {
  local line="$1"
  # keep short
  local snippet; snippet="$(echo "$line" | head -c 200)"
  echo "[$(ts)] ComfyUI: loading models… ${snippet} (pod=${POD_ID})"
}

# Rule: "Error" (send the first error line, then cool down)
RULE_ERR_KEY="error"
RULE_ERR_REGEX='\[ERROR\]|^ERROR '
RULE_ERR_COOLDOWN=30
rule_err_message() {
  local line="$1"
  local snippet; snippet="$(echo "$line" | head -c 240)"
  echo "[$(ts)] ComfyUI: ERROR — ${snippet} (pod=${POD_ID})"
}

# ==============================================================================
# Optional: ComfyUI readiness probe (more reliable than parsing for URLs/ports)
# ==============================================================================
if [[ "$READY_PROBE" == "1" ]]; then
  (
    # Only send once
    while true; do
      if curl -fsS -m 2 "${COMFY_URL}/" >/dev/null 2>&1; then
        post "[$(ts)] ComfyUI is ready: ${COMFY_URL} (pod=${POD_ID})"
        break
      fi
      sleep "$POLL_SECS"
    done
  ) &
fi

# ==============================================================================
# Tail the log and evaluate rules
# ==============================================================================
mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
touch "$LOG_FILE" 2>/dev/null || true

post "[$(ts)] ComfyUI ntfy log watcher started (log=${LOG_FILE}, topic=${NTFY_TOPIC}, pod=${POD_ID})"

# tail -F follows log rotations/recreates
tail -n 0 -F "$LOG_FILE" | strip_ansi | while IFS= read -r line; do
  # DONE
  if echo "$line" | grep -Eq "$RULE_DONE_REGEX"; then
    if can_fire "$RULE_DONE_KEY" "$RULE_DONE_COOLDOWN"; then
      post "$(rule_done_message "$line")"
    fi
    continue
  fi

  # ERROR
  if echo "$line" | grep -Eq "$RULE_ERR_REGEX"; then
    if can_fire "$RULE_ERR_KEY" "$RULE_ERR_COOLDOWN"; then
      post "$(rule_err_message "$line")"
    fi
    continue
  fi

  # GOT PROMPT
  if echo "$line" | grep -Eq "$RULE_GOT_REGEX"; then
    if can_fire "$RULE_GOT_KEY" "$RULE_GOT_COOLDOWN"; then
      post "$(rule_got_message "$line")"
    fi
    continue
  fi

  # MODEL LOADING (noisy)
  if echo "$line" | grep -Eq "$RULE_LOAD_REGEX"; then
    if can_fire "$RULE_LOAD_KEY" "$RULE_LOAD_COOLDOWN"; then
      post "$(rule_load_message "$line")"
    fi
    continue
  fi
done
