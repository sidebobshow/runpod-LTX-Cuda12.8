#!/usr/bin/env bash
set -euo pipefail
while true; do
  /usr/local/bin/workflow-backup.sh || echo "$(date -u) workflow-backup failed" >> /workspace/runpod-slim/logs/workflow-backup-loop.err
  sleep 300
done

