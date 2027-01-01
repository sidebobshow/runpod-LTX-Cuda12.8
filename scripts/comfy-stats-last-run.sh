#!/usr/bin/env bash
set -euo pipefail

# stats-comfy-last-run.sh
#
# Summarizes the LAST COMPLETED ComfyUI run (from "got prompt" -> "Prompt executed in")
# from a ComfyUI log file, and correlates milestones with /tmp/memlog.csv.
#
# Key behaviors:
# - Writes report to: /workspace/runpod-slim/logs/
# - Puts ALL summary (times + mem) at the END of the report
# - Truncates any output line longer than MAX_LINE_LEN and appends: "… [TRUNCATED]"
# - Milestone matching improved:
#     - VideoVAE: matches "Requested to load VideoVAE" OR "Model VideoVAE prepared"
#     - AudioVAE: matches "Requested to load AudioVAE" OR "Model AudioVAE prepared"
#
# Optional metadata for output filename (set as env vars before running):
#   WORKFLOW_NAME  (e.g. "Video LTX_I2V_Extend (Prompt select and ref frames)")
#   VIDEO_RES      (e.g. "1024p")
#   VIDEO_FRAMES   (e.g. "240")
#
# GPU tag is auto-detected via nvidia-smi (falls back to "unknowngpu").

LOG="${1:-/tmp/comfyui.log}"
MEMLOG="${MEMLOG:-/tmp/memlog.csv}"

WORKFLOW_NAME="${WORKFLOW_NAME:-unknown_workflow}"
VIDEO_RES="${VIDEO_RES:-unknownres}"
VIDEO_FRAMES="${VIDEO_FRAMES:-unknownf}"

OUT_DIR="/workspace/runpod-slim/logs"
MAX_LINE_LEN="${MAX_LINE_LEN:-500}"

mkdir -p "$OUT_DIR"

[[ -f "$LOG" ]] || { echo "Log file not found: $LOG" >&2; exit 1; }

sanitize() {
  echo "$1" | tr ' /:\\|"\t' '_________' | tr -cd 'A-Za-z0-9._-()' | sed 's/__\+/_/g'
}

truncate_line() {
  python3 - "$MAX_LINE_LEN" <<'PY'
import sys
maxlen = int(sys.argv[1])
for line in sys.stdin:
    line=line.rstrip("\n")
    if len(line) > maxlen:
        line = line[:maxlen] + "… [TRUNCATED]"
    print(line)
PY
}

extract_ts() {
  sed -nE '
    s/^\[([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2},[0-9]+)\].*/\1/p;
    t;
    s/^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+).*/\1/p;
  '
}

ts_first_from_block() {
  local block="$1"
  local re="$2"
  printf "%s\n" "$block" | grep -m1 -E "$re" | extract_ts || true
}

to_epoch() {
  local ts="$1"
  python3 -c 'import datetime,sys; ts=sys.argv[1];
fmt = ("%Y-%m-%dT%H:%M:%S.%f" if ("T" in ts and "." in ts) else
       "%Y-%m-%dT%H:%M:%S"   if ("T" in ts) else
       "%Y-%m-%d %H:%M:%S,%f");
dt=datetime.datetime.strptime(ts, fmt);
print(int(dt.timestamp()))' "$ts"
}

bytes_to_gib() {
  local b="$1"
  [[ -z "$b" || "$b" == "-1" ]] && { echo "NA"; return; }
  python3 - "$b" <<'PY'
import sys
b=int(sys.argv[1])
print(f"{b/(1024**3):.2f}")
PY
}

kb_to_gib() {
  local kb="$1"
  [[ -z "$kb" || "$kb" == "-1" ]] && { echo "NA"; return; }
  python3 - "$kb" <<'PY'
import sys
kb=int(sys.argv[1])
print(f"{kb/(1024**2):.2f}")
PY
}

memline_at_or_before_epoch() {
  local target_ep="$1"
  [[ -f "$MEMLOG" ]] || { echo ""; return; }

  python3 - "$MEMLOG" "$target_ep" <<'PY'
import sys, datetime
path=sys.argv[1]
target=int(sys.argv[2])

best=None
with open(path, "r", errors="replace") as f:
    for line in f:
        line=line.strip()
        if not line or line.startswith("ts,"):
            continue
        parts=line.split(",", 1)
        if len(parts) < 2:
            continue
        ts_str=parts[0]
        try:
            dt=datetime.datetime.strptime(ts_str, "%Y-%m-%d %H:%M:%S")
        except Exception:
            continue
        ep=int(dt.timestamp())
        if ep <= target and (best is None or ep >= best[0]):
            best=(ep, line)

if best:
    print(best[1])
PY
}

mem_fields_for_ts() {
  # returns: used_gib limit_gib rss_gib gpu_mib util_pct
  local ts="$1"
  [[ -z "$ts" ]] && { echo "NA NA NA NA NA"; return; }
  local ep line
  ep="$(to_epoch "$ts")"
  line="$(memline_at_or_before_epoch "$ep")"
  [[ -z "$line" ]] && { echo "NA NA NA NA NA"; return; }

  IFS=',' read -r _ts mem_cur_b mem_max_b proc_rss_kb gpu_mem_mib gpu_util_pct <<<"$line"
  local mem_cur_gib mem_max_gib rss_gib
  mem_cur_gib="$(bytes_to_gib "${mem_cur_b:-}")"
  mem_max_gib="$(bytes_to_gib "${mem_max_b:-}")"
  rss_gib="$(kb_to_gib "${proc_rss_kb:-}")"
  echo "${mem_cur_gib} ${mem_max_gib} ${rss_gib} ${gpu_mem_mib:-NA} ${gpu_util_pct:-NA}"
}

fmt_mem_fields() {
  local used="$1" limit="$2" rss="$3" gpu="$4" util="$5"
  printf "container=%s/%sGiB proc_rss=%sGiB gpu=%sMiB util=%s%%" "$used" "$limit" "$rss" "$gpu" "$util"
}

# GPU tag for filename (no pod id)
GPU_NAME="$(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | head -n1 || echo unknowngpu)"
GPU_TAG="$(sanitize "$GPU_NAME")"

# ---------- find last completed block ----------
mapfile -t got_lines < <(grep -n "got prompt" "$LOG" | cut -d: -f1)
((${#got_lines[@]})) || { echo "No 'got prompt' found in $LOG" >&2; exit 2; }

completed_block=""
for ((i=${#got_lines[@]}-1; i>=0; i--)); do
  start_line="${got_lines[$i]}"
  next_line=""
  if (( i < ${#got_lines[@]}-1 )); then next_line="${got_lines[$((i+1))]}"; fi

  block="$(tail -n +$start_line "$LOG")"
  if [[ -n "$next_line" ]]; then
    head_count=$(( next_line - start_line ))
    block="$(printf "%s\n" "$block" | head -n "$head_count")"
  fi

  end_rel_line="$(printf "%s\n" "$block" | grep -n -m1 "Prompt executed in" | cut -d: -f1 || true)"
  if [[ -n "$end_rel_line" ]]; then
    completed_block="$(printf "%s\n" "$block" | head -n "$end_rel_line")"
    break
  fi
done
[[ -n "$completed_block" ]] || { echo "No completed run found." >&2; exit 3; }

start_ts="$(ts_first_from_block "$completed_block" "got prompt")"
end_ts="$(ts_first_from_block "$completed_block" "Prompt executed in")"

wf="$(sanitize "$WORKFLOW_NAME")"
out="$OUT_DIR/${wf}__gpu-${GPU_TAG}__${VIDEO_RES}__${VIDEO_FRAMES}f__$(date +%Y%m%d_%H%M%S).log"

if [[ -z "$start_ts" || -z "$end_ts" ]]; then
  {
    echo "=== Log: $LOG"
    echo "=== Memlog: $MEMLOG"
    echo "=== Workflow: $WORKFLOW_NAME"
    echo "=== GPU: $GPU_NAME"
    echo "=== Target: ${VIDEO_RES}, ${VIDEO_FRAMES} frames"
    echo "=== Could not parse timestamps. Printing block only."
    echo
    printf "%s\n" "$completed_block" | truncate_line
    echo
    echo "=== Saved report: $out"
  } | tee "$out"
  exit 0
fi

start_ep="$(to_epoch "$start_ts")"
end_ep="$(to_epoch "$end_ts")"
total=$(( end_ep - start_ep ))

offset() {
  local ts="$1"
  [[ -z "$ts" ]] && { echo "NA"; return; }
  echo $(( $(to_epoch "$ts") - start_ep ))
}

# Milestones
first_loaded_ts="$(ts_first_from_block "$completed_block" "loaded completely;")"
video_req_ts="$(ts_first_from_block "$completed_block" "Requested to load VideoVAE|Model VideoVAE prepared")"
audio_req_ts="$(ts_first_from_block "$completed_block" "Requested to load AudioVAE|Model AudioVAE prepared")"
gguf_ts="$(ts_first_from_block "$completed_block" "gguf qtypes:")"
compiler_ts="$(ts_first_from_block "$completed_block" "Comfy model compiler graph breaks")"
prompt_exec_ts="$end_ts"

# Sampling-ish duration
s_start_ts="$(ts_first_from_block "$completed_block" "Model Initializing|\\| 0/|0%\\|")"
s_end_ts="$(ts_first_from_block "$completed_block" "100%\\|")"
if [[ -n "$s_start_ts" && -n "$s_end_ts" ]]; then
  sampling=$(( $(to_epoch "$s_end_ts") - $(to_epoch "$s_start_ts") ))
else
  lc_ts="$(ts_first_from_block "$completed_block" "loaded completely;")"
  if [[ -n "$lc_ts" ]]; then
    sampling=$(( end_ep - $(to_epoch "$lc_ts") ))
  else
    sampling="NA"
  fi
fi

# Offload/unload lines
off_re="Unloaded partially:|loaded partially;|offloaded|buffer reserved|lowvram|models unloaded\\."
off_lines="$(printf "%s\n" "$completed_block" | grep -E "$off_re" || true)"
off_count="$(printf "%s\n" "$off_lines" | grep -c . 2>/dev/null || true)"

# ---------- write report (summary at end) ----------
{
  echo "=== Log: $LOG"
  echo "=== Memlog: $MEMLOG"
  echo "=== Workflow: $WORKFLOW_NAME"
  echo "=== GPU: $GPU_NAME"
  echo "=== Target: ${VIDEO_RES}, ${VIDEO_FRAMES} frames"
  echo "=== Last COMPLETED run: $start_ts  →  $end_ts  (total ${total}s)"
  echo

  echo "=== Run block (got prompt → Prompt executed in):"
  printf "%s\n" "$completed_block" | truncate_line

  echo
  echo "=== Summary (times + mem snapshots)"
  printf "Total time:                 %ss\n" "$total"
  printf "Sampling-ish duration:      %ss\n" "$sampling"

  one() {
    local label="$1" ts="$2"
    local off="$(offset "$ts")"
    read -r mu ml mr mg mut < <(mem_fields_for_ts "$ts")
    local mem="$(fmt_mem_fields "$mu" "$ml" "$mr" "$mg" "$mut")"
    printf "%-26s +%ss  |  %s\n" "$label" "$off" "$mem"
  }

  one "Main GGUF first seen:"       "$gguf_ts"
  one "First loaded completely:"    "$first_loaded_ts"
  one "VideoVAE requested/prep:"    "$video_req_ts"
  one "AudioVAE requested/prep:"    "$audio_req_ts"
  one "Compiler diagnostics:"       "$compiler_ts"
  one "Start (got prompt):"         "$start_ts"
  one "End (prompt executed):"      "$prompt_exec_ts"

  printf "Offload/unload line count:  %s\n" "${off_count}"

  if [[ -n "$off_lines" ]]; then
    echo
    echo "Offload/unload lines:"
    printf "%s\n" "$off_lines" | truncate_line
  fi

  echo
  echo "=== Saved report: $out"
} | tee "$out"
