#!/usr/bin/env bash
set -Eeuo pipefail

###############################################################################
# 1) Sync scripts/*.sh from GitHub to /usr/local/bin (FAIL-FAST, debuggable)
###############################################################################
echo "[boot] Syncing scripts/*.sh from GitHub -> /usr/local/bin"

curl -sSL -H 'User-Agent: runpod-startup' \
  -w "\n__HTTP_CODE__=%{http_code}\n" \
  "https://api.github.com/repos/sidebobshow/runpod-LTX-Cuda12.8/contents/scripts?ref=main" \
| python3 - <<'PY' \
| while read -r url; do
import sys, json, re

data = sys.stdin.read()

m = re.search(r"\n__HTTP_CODE__=(\d+)\n$", data)
code = int(m.group(1)) if m else 0
body = re.sub(r"\n__HTTP_CODE__=\d+\n$", "", data)

if code != 200:
    print(f"[boot] ERROR: GitHub API HTTP {code}", file=sys.stderr)
    print("[boot] Response head:", body[:300].replace("\n","\\n"), file=sys.stderr)
    raise SystemExit(22)

try:
    j = json.loads(body)
except Exception as e:
    print(f"[boot] ERROR: GitHub API response not JSON: {e}", file=sys.stderr)
    print("[boot] Response head:", body[:300].replace("\n","\\n"), file=sys.stderr)
    raise SystemExit(22)

urls = [
    i.get("download_url") for i in j
    if i.get("type") == "file"
    and str(i.get("name","")).endswith(".sh")
    and i.get("download_url")
]

if not urls:
    print("[boot] ERROR: No .sh files found in repo scripts/ folder", file=sys.stderr)
    raise SystemExit(22)

for u in urls:
    print(u)
PY
  name="$(basename "$url")"
  echo "[boot] script: $name"
  curl -fsSL "$url" -o "/usr/local/bin/$name.tmp"
  mv -f "/usr/local/bin/$name.tmp" "/usr/local/bin/$name"
  chmod +x "/usr/local/bin/$name"
done

echo "[boot] Script sync OK"

###############################################################################
# 2) Fetch model lists (FAIL-FAST, prints the exact URL being fetched)
###############################################################################
mkdir -p /workspace/runpod-slim

if [[ -z "${MODEL_LIST_URL:-}" ]]; then
  echo "[boot] ERROR: MODEL_LIST_URL is empty/unset" >&2
  exit 22
fi
echo "[boot] Fetching model list:"
echo "[boot]   MODEL_LIST_URL=$MODEL_LIST_URL"
echo "[boot]   -> /workspace/runpod-slim/model-list.txt"
curl -fSL "$MODEL_LIST_URL" -o /workspace/runpod-slim/model-list.txt
echo "[boot] Model list fetched OK ($(wc -l < /workspace/runpod-slim/model-list.txt) lines)"

if [[ -z "${LORA_LIST_URL:-}" ]]; then
  echo "[boot] ERROR: LORA_LIST_URL is empty/unset" >&2
  exit 22
fi
echo "[boot] Fetching lora list:"
echo "[boot]   LORA_LIST_URL=$LORA_LIST_URL"
echo "[boot]   -> /workspace/runpod-slim/lora-list.txt"
curl -fSL "$LORA_LIST_URL" -o /workspace/runpod-slim/lora-list.txt
echo "[boot] Lora list fetched OK ($(wc -l < /workspace/runpod-slim/lora-list.txt) lines)"

###############################################################################
# 3) Download assets
###############################################################################
/usr/local/bin/download-assets.sh /workspace/runpod-slim/model-list.txt
/usr/local/bin/download-assets.sh /workspace/runpod-slim/lora-list.txt &

###############################################################################
# 4) Optional background helpers
###############################################################################
/usr/local/bin/pod-mem-log.sh &
/usr/local/bin/auto-stop-mtime.sh &

###############################################################################
# 5) Hand off to the original Runpod ComfyUI startup
###############################################################################
exec /start.sh.base "$@"
