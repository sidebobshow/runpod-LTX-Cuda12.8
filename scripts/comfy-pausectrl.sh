#!/usr/bin/env bash
set -euo pipefail

COMFY_URL="${COMFY_URL:-http://127.0.0.1:8188}"
PYTHON_BIN="${PYTHON_BIN:-python3}"

# If you use a custom start command, edit this:
COMFY_RESTART_CMD=(
  bash -lc
  "cd /opt/runpod-slim/ComfyUI && source .venv-cu128/bin/activate && nohup python main.py --listen 0.0.0.0 --port 8188 --enable-cors-header --user-directory /workspace/user --output-directory /workspace/runpod-slim/output --verbose INFO /tmp/comfyui.log >/tmp/comfyui.nohup.log 2>&1 &"
)

die() { echo "[pausectl] $*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }

need curl
need "$PYTHON_BIN"

fetch_queue_json() {
  curl -fsS "${COMFY_URL}/queue"
}

scan_queue() {
  # prints a human-friendly summary + also writes machine-readable JSON to /tmp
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
            # some builds nest metadata differently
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
    for node_id, node in prompt_dict.items():
        if not isinstance(node, dict):
            continue
        ct = node.get("class_type")
        if ct in ("PauseWorkflowNodeWithSound", "PauseWorkflowNode"):
            pause_ids.append(str(node_id))
    return pause_ids

def summarize(items, label):
    print(f"== {label} ==")
    if not items:
        print("(none)")
        return
    for item in items:
        pid = get_prompt_id(item)
        wf = guess_workflow_name(item)
        prompt = get_prompt_dict(item)
        pauses = find_pause_nodes(prompt)
        print(f"- prompt_id: {pid}" + (f" | workflow: {wf}" if wf else ""))
        if pauses:
            print(f"  pause node_id(s): {', '.join(pauses)}")
        else:
            print("  pause node_id(s): (none)")

summarize(running, "queue_running")
summarize(pending, "queue_pending")

# machine-readable: print JSON block with pause ids
out = {"running": [], "pending": []}
for item in running:
    out["running"].append({
        "prompt_id": get_prompt_id(item),
        "workflow": guess_workflow_name(item),
        "pause_node_ids": find_pause_nodes(get_prompt_dict(item)),
    })
for item in pending:
    out["pending"].append({
        "prompt_id": get_prompt_id(item),
        "workflow": guess_workflow_name(item),
        "pause_node_ids": find_pause_nodes(get_prompt_dict(item)),
    })
print("\n__PAUSECTL_JSON__")
print(json.dumps(out))
PY
}

extract_pause_json() {
  # reads scan_queue output from stdin, prints just the JSON after marker
  awk 'f{print} /__PAUSECTL_JSON__/{f=1}' | tail -n +2
}

post() {
  local path="$1"
  shift
  curl -fsS -X POST "${COMFY_URL}${path}" "$@"
}

pause_continue() { post "/pause_workflow/continue/$1" >/dev/null; }
pause_cancel()   { post "/pause_workflow/cancel/$1"   >/dev/null; }
pause_cancel_all(){ post "/pause_workflow/cancel"     >/dev/null; }
interrupt_all()  { post "/interrupt"                  >/dev/null; }

restart_comfyui() {
  echo "[pausectl] stopping ComfyUI (pkill python main.py)..."
  pkill -f 'python.*main.py' 2>/dev/null || true
  sleep 1
  echo "[pausectl] starting ComfyUI..."
  "${COMFY_RESTART_CMD[@]}" >/dev/null 2>&1 || true
  echo "[pausectl] started (check ${COMFY_URL} in ~10-60s)."
}

queue_has_pause_running() {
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
  echo
  echo "-----------------------------"
  out="$(scan_queue)"
  echo "$out"

  pj="$(echo "$out" | extract_pause_json || echo '{}')"

  echo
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

  # Verify / show whether pauses remain
  echo
  echo -n "[pausectl] verifying queue... "
  if [[ "$(queue_has_pause_running)" == "yes" ]]; then
    echo "pause still present in queue_running."
    echo "[pausectl] You can try another action."
  else
    echo "no pause nodes detected in queue_running."
  fi
done
