#!/usr/bin/env bash
set -euo pipefail

# comfy-pausectl.sh
#
# Interactive helper to detect and control PauseWorkflowNode/PauseWorkflowNodeWithSound.
#
# Improvements vs prior draft:
# - Clearer headings + “STATE:” lines
# - No fragile JSON parsing for “verify” (we re-scan /queue and just look for pause nodes)
# - Avoids piping huge JSON into python for verification
#
# What it does:
# - Pulls /queue
# - Summarizes queue_running + queue_pending
# - Extracts pause node_id(s) from queue_running items
# - Lets you Continue/Cancel by node_id, Cancel All, Interrupt, or Restart ComfyUI

COMFY_URL="${COMFY_URL:-http://127.0.0.1:8188}"
PYTHON_BIN="${PYTHON_BIN:-python3}"

# If you use a custom start command, edit this:
COMFY_RESTART_CMD=(
  bash -lc
  "cd /opt/runpod-slim/ComfyUI && source .venv-cu128/bin/activate && nohup python main.py --listen 0.0.0.0 --port 8188 --enable-cors-header --user-directory /workspace/user --output-directory /workspace/runpod-slim/output --verbose INFO /tmp/comfyui.log >/tmp/comfyui.nohup.log 2>&1 &"
)

die() { echo "[pausectl] ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }

need curl
need "$PYTHON_BIN"

hr() { echo "============================================================"; }
ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }

fetch_queue_json() {
  # /queue can be huge; we still fetch it, but we only parse it in python (no head/tail piping).
  curl -fsS "${COMFY_URL}/queue"
}

post() {
  local path="$1"
  shift
  curl -fsS -X POST "${COMFY_URL}${path}" "$@"
}

pause_continue()  { post "/pause_workflow/continue/$1" >/dev/null; }
pause_cancel()    { post "/pause_workflow/cancel/$1"   >/dev/null; }
pause_cancel_all() { post "/pause_workflow/cancel"     >/dev/null; }
interrupt_all()   { post "/interrupt"                  >/dev/null; }

restart_comfyui() {
  hr
  echo "[pausectl] $(ts) STATE: Restarting ComfyUI"
  echo "[pausectl] Killing python main.py (if running)..."
  pkill -f 'python.*main.py' 2>/dev/null || true
  sleep 1
  echo "[pausectl] Starting ComfyUI..."
  "${COMFY_RESTART_CMD[@]}" >/dev/null 2>&1 || true
  echo "[pausectl] Started. Give it ~10-60s, then refresh the web UI."
  hr
}

scan_and_print() {
  # Writes queue JSON to a temp file, then prints a clean summary + machine JSON marker.
  local qfile="/tmp/comfy_queue.json"
  fetch_queue_json > "$qfile"

  "$PYTHON_BIN" - "$qfile" <<'PY'
import json, sys

qfile = sys.argv[1]
q = json.load(open(qfile, "r", encoding="utf-8"))

running = q.get("queue_running") or []
pending = q.get("queue_pending") or []

def get_prompt_id(item):
    if isinstance(item, list) and len(item) >= 2:
        return item[1]
    return None

def get_prompt_dict(item):
    if isinstance(item, list) and len(item) >= 3 and isinstance(item[2], dict):
        return item[2]
    return {}

def guess_workflow_name(item):
    # Best-effort; may not exist depending on build.
    try:
        extra = item[3] if isinstance(item, list) and len(item) > 3 else {}
        if isinstance(extra, dict):
            for path in [
                ("extra","workflow_metadata","name"),
                ("workflow_metadata","name"),
                ("extra","workflow_metadata","workflow_name"),
                ("workflow_metadata","workflow_name"),
            ]:
                cur = extra
                ok = True
                for k in path:
                    if isinstance(cur, dict) and k in cur:
                        cur = cur[k]
                    else:
                        ok = False
                        break
                if ok and isinstance(cur, str) and cur.strip():
                    return cur.strip()
    except Exception:
        pass
    return None

def find_pause_nodes(prompt_dict):
    pause_ids = []
    pause_types = set()
    for node_id, node in prompt_dict.items():
        if not isinstance(node, dict):
            continue
        ct = node.get("class_type")
        if ct in ("PauseWorkflowNodeWithSound", "PauseWorkflowNode"):
            pause_ids.append(str(node_id))
            pause_types.add(ct)
    return pause_ids, sorted(pause_types)

def summarize(items, label):
    print(f"{label}:")
    if not items:
        print("  (none)")
        return []
    out = []
    for item in items:
        pid = get_prompt_id(item)
        wf = guess_workflow_name(item)
        prompt = get_prompt_dict(item)
        pauses, pause_types = find_pause_nodes(prompt)
        out.append({
            "prompt_id": pid,
            "workflow": wf,
            "pause_node_ids": pauses,
            "pause_node_types": pause_types,
        })
        line = f"  - prompt_id: {pid}"
        if wf:
            line += f" | workflow: {wf}"
        print(line)
        if pauses:
            print(f"    PAUSE DETECTED: yes")
            print(f"    pause node_id(s): {', '.join(pauses)}")
            print(f"    pause type(s): {', '.join(pause_types) if pause_types else '(unknown)'}")
        else:
            print(f"    PAUSE DETECTED: no")
    return out

print()
print("== COMFYUI QUEUE SUMMARY ==")
running_out = summarize(running, "queue_running")
pending_out = summarize(pending, "queue_pending")

state = "IDLE"
if running_out:
    state = "RUNNING"
    if any(x["pause_node_ids"] for x in running_out):
        state = "RUNNING (PAUSED - waiting for continue/cancel)"
elif pending_out:
    state = "PENDING (waiting behind something)"

print()
print(f"STATE: {state}")

print("\n__PAUSECTL_JSON__")
print(json.dumps({"running": running_out, "pending": pending_out, "state": state}))
PY
}

extract_json() {
  awk 'f{print} /__PAUSECTL_JSON__/{f=1}' | tail -n +2
}

has_pause_in_running() {
  # Robust verification: fetch /queue and just scan for pause class types in queue_running portion.
  # This avoids broken-pipe JSON decoding problems.
  fetch_queue_json | "$PYTHON_BIN" - <<'PY'
import json, sys
q = json.load(sys.stdin)
running = q.get("queue_running") or []
for item in running:
    if isinstance(item, list) and len(item) >= 3 and isinstance(item[2], dict):
        for node in item[2].values():
            if isinstance(node, dict) and node.get("class_type") in ("PauseWorkflowNodeWithSound","PauseWorkflowNode"):
                print("yes")
                sys.exit(0)
print("no")
PY
}

while true; do
  hr
  echo "[pausectl] $(ts)"
  out="$(scan_and_print)"
  echo "$out"
  pj="$(echo "$out" | extract_json || echo '{}')"
  hr

  echo "Actions:"
  echo "  1) Continue a pause node_id"
  echo "  2) Cancel a pause node_id"
  echo "  3) Cancel ALL pause nodes"
  echo "  4) Interrupt (global)"
  echo "  5) Restart ComfyUI"
  echo "  6) Refresh status"
  echo "  0) Exit"
  echo -n "Choose: "
  read -r choice

  case "$choice" in
    1)
      echo -n "Enter node_id to continue: "
      read -r nid
      pause_continue "$nid" || echo "[pausectl] continue failed"
      ;;
    2)
      echo -n "Enter node_id to cancel: "
      read -r nid
      pause_cancel "$nid" || echo "[pausectl] cancel failed"
      ;;
    3)
      pause_cancel_all || echo "[pausectl] cancel-all failed"
      ;;
    4)
      interrupt_all || echo "[pausectl] interrupt failed"
      ;;
    5)
      restart_comfyui
      ;;
    6)
      ;;
    0)
      exit 0
      ;;
    *)
      echo "Unknown choice"
      ;;
  esac

  # verification (best-effort)
  echo
  echo -n "[pausectl] verifying pause state... "
  if [[ "$(has_pause_in_running)" == "yes" ]]; then
    echo "PAUSE STILL PRESENT in queue_running."
  else
    echo "No pause nodes detected in queue_running."
  fi
done
