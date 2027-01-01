#!/usr/bin/env bash
set -euo pipefail

# comfy-get-assets.sh (HF-only via huggingface_hub + hf_xet when available; no progress spam)
#
# Usage:
#   comfy-get-assets.sh <list-filename>
#
# Looks for lists in:
#   /opt/runpod-slim/asset-lists/<list-filename>
#
# List format:
#   hf  owner/repo  local_name  local_subfolder  path_in_repo
#
# Behavior:
# - Skips blank lines and lines starting with #
# - Downloads via hf_hub_download (uses HF_TOKEN if set)
# - Writes to <dest>.part then atomic rename
# - Skips if destination file already exists
# - Logs only start + done/error per file
# - Sends one ntfy notification when the list completes (success/fail), includes list name

ASSET_LISTS_DIR="/opt/runpod-slim/asset-lists"
MODELS_ROOT="/opt/runpod-slim/ComfyUI/models"

# ntfy settings
NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"

ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }

ntfy_post() {
  # Best effort; never fail the script if ntfy fails
  local msg="${1:-}"
  command -v curl >/dev/null 2>&1 || { echo "[dl] ntfy: curl not found; skipping"; return 0; }
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || {
    echo "[dl] ntfy: send failed (continuing)"
    return 0
  }
}

LIST_NAME="${1:-}"

if [[ -z "$LIST_NAME" ]]; then
  echo "[dl] No list filename provided."
  echo "[dl] Available lists in $ASSET_LISTS_DIR:"
  ls -1 "$ASSET_LISTS_DIR" 2>/dev/null | sed 's/^/  - /' || echo "  (none found)"
  echo
  echo "Usage: comfy-get-assets.sh <list-filename>"
  exit 0
fi

LIST_FILE="${ASSET_LISTS_DIR}/${LIST_NAME}"

if [[ ! -f "$LIST_FILE" ]]; then
  echo "[dl] List file not found: $LIST_FILE (nothing to download, exiting)"
  exit 0
fi

if [[ ! -s "$LIST_FILE" ]]; then
  echo "[dl] List file empty: $LIST_FILE (nothing to download, exiting)"
  exit 0
fi

mkdir -p "$MODELS_ROOT"

echo "[dl] Using list: $LIST_FILE"
echo "[dl] Models root: $MODELS_ROOT"

set +e
python3 - "$LIST_FILE" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, shutil, time
from huggingface_hub import hf_hub_download

list_file = sys.argv[1]
models_root = sys.argv[2]

seen = 0
ok = True

def iter_entries(path):
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            # allow inline comments starting with ' #'
            hash_pos = line.find(" #")
            if hash_pos != -1:
                line = line[:hash_pos].rstrip()
                if not line:
                    continue
            try:
                parts = shlex.split(line)
            except ValueError:
                print(f"[dl] Skipping unparsable line: {raw!r}", file=sys.stderr)
                continue
            yield parts, raw

for parts, raw in iter_entries(list_file):
    if not parts:
        continue
    seen += 1

    src = parts[0].lower()
    if src != "hf":
        print(f"[dl] Skipping non-HF line (this script is HF-only): {raw!r}", file=sys.stderr)
        ok = False
        continue

    if len(parts) < 5:
        print(f"[dl] Skipping HF line (need: hf repo local_name local_subfolder repo_path): {raw!r}", file=sys.stderr)
        ok = False
        continue

    repo_id    = parts[1]
    local_name = parts[2]
    subfolder  = parts[3]
    repo_path  = parts[4]

    out_dir = os.path.join(models_root, subfolder)
    os.makedirs(out_dir, exist_ok=True)
    out_path = os.path.join(out_dir, local_name)

    if os.path.exists(out_path):
        print(f"[dl] Exists, skipping: {out_path}")
        continue

    tag = f"hf {repo_id}:{repo_path}"
    print(f"[dl] {tag} -> {out_path}")

    tmp_path = out_path + ".part"
    t0 = time.time()

    try:
        # Downloads to HF cache; uses HF_TOKEN from env automatically if needed.
        cached_path = hf_hub_download(repo_id=repo_id, filename=repo_path)
    except Exception as e:
        ok = False
        print(f"[dl] ERROR: hf_hub_download failed for {tag}: {e}", file=sys.stderr)
        continue

    try:
        # Copy from cache to destination .part then atomic rename
        shutil.copyfile(cached_path, tmp_path)
        os.replace(tmp_path, out_path)
    except Exception as e:
        ok = False
        print(f"[dl] ERROR: failed to place file for {tag}: {e}", file=sys.stderr)
        try:
            if os.path.exists(tmp_path):
                os.remove(tmp_path)
        except Exception:
            pass
        continue

    dt = max(0.001, time.time() - t0)
    size = os.path.getsize(out_path)
    speed = int(size / dt)
    print(f"[dl] done bytes={size} wall_time={dt:.3f}s speed={speed}B/s")

if seen == 0:
    print("[dl] No usable entries (file may be comments-only).")
    raise SystemExit(0)

print("[dl] Done.")
raise SystemExit(0 if ok else 1)
PY
rc=$?
set -e

if [[ $rc -eq 0 ]]; then
  ntfy_post "[$(ts)] comfy-get-assets.sh: completed list '${LIST_NAME}' successfully."
else
  ntfy_post "[$(ts)] comfy-get-assets.sh: FAILED list '${LIST_NAME}' (exit ${rc}). Check logs."
fi

exit "$rc"
