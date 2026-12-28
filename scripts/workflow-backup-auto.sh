#!/usr/bin/env bash
set -euo pipefail

LOG="/workspace/runpod-slim/logs/workflow-backup-loop.log"
mkdir -p "$(dirname "$LOG")"

while true; do
  {
    echo "----- $(date -u '+%Y-%m-%d %H:%M:%SZ') loop tick -----"
    /usr/local/bin/workflow-backup.sh
    echo
  } >>"$LOG" 2>&1

  sleep 300
done
