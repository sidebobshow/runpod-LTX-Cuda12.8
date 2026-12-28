#!/usr/bin/env bash
set -euo pipefail
while true; do
  /usr/local/bin/workflow-backup.sh || true
  sleep 300   # 5 minutes
done
