#!/usr/bin/env bash
set -euo pipefail

OUT="${1:-/tmp/memlog.csv}"

echo "ts,cgroup_mem_current_bytes,cgroup_mem_max_bytes,proc_rss_kb,gpu_mem_used_mib,gpu_util_pct" > "$OUT"

# Wait until main.py is running
while true; do
  PID="$(pgrep -f 'python main.py' | head -n1 || true)"
  if [[ -n "$PID" ]]; then
    break
  fi
  sleep 1
done

# Main logging loop
while true; do
  ts="$(date '+%Y-%m-%d %H:%M:%S')"

  mem_cur="$(cat /sys/fs/cgroup/memory.current 2>/dev/null || echo -1)"
  mem_max="$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo -1)"

  if [[ -r "/proc/${PID}/status" ]]; then
    rss_kb="$(awk '/^VmRSS:/ {print $2}' /proc/${PID}/status)"
  else
    rss_kb="-1"
  fi

  if command -v nvidia-smi >/dev/null 2>&1; then
    gpu="$(nvidia-smi --query-gpu=memory.used,utilization.gpu --format=csv,noheader,nounits | head -n1 || true)"
    gpu_mem="$(awk -F',' '{gsub(/ /,"",$1); print $1}' <<<"$gpu")"
    gpu_util="$(awk -F',' '{gsub(/ /,"",$2); print $2}' <<<"$gpu")"
  else
    gpu_mem="-1"; gpu_util="-1"
  fi

  echo "${ts},${mem_cur},${mem_max},${rss_kb},${gpu_mem},${gpu_util}" >> "$OUT"
  sleep 1
done

