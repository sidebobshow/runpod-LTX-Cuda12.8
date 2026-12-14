#!/usr/bin/env bash
set -euo pipefail

# download-assets.sh
#
# Usage:
#   download-assets.sh <list-filename> [/opt/runpod-slim/ComfyUI/models]
#
# Looks for lists in:
#   /opt/runpod-slim/asset-lists/<list-filename>
#
# List format (your current format):
#   hf  owner/repo  local_name  local_subfolder  path_in_repo
#
# Behavior:
# - Skips blank lines and lines starting with #
# - Downloads to <dest>.part then atomic rename
# - Skips if destination file already exists
# - Logs only start + done/error per file (no periodic progress output)

ASSET_LISTS_DIR="/opt/runpod-slim/asset-lists"

LIST_NAME="${1:?missing list filename (e.g. model-list-qwen.txt)}"
LIST_FILE="${ASSET_LISTS_DIR}/${LIST_NAME}"

MODELS_ROOT="${2:-/opt/runpod-slim/ComfyUI/models}"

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

python3 - "$LIST_FILE" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, subprocess, time

from urllib.parse import quote

list_file = sys.argv[1]
models_root = sys.argv[2]

seen = 0
ok = True

def run(cmd):
    # capture output so curl progress bars don't spam (we use --silent anyway)
    return subprocess.run(cmd, capture_output=True, text=True)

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

    url = f"https://huggingface.co/{repo_id}/resolve/main/{quote(repo_path)}"
    tag = f"hf {repo_id}:{repo_path}"

    print(f"[dl] {tag} -> {out_path}")

    tmp_path = out_path + ".part"
    t0 = time.time()

    hf_token = os.environ.get("HF_TOKEN")
    headers = ["-H", f"Authorization: Bearer {hf_token}"] if hf_token else []

    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error",
           "--write-out", " done_http=%{http_code} bytes=%{size_download} time=%{time_total}s speed=%{speed_download}B/s\n",
           "-o", tmp_path] + headers + [url]

    r = run(cmd)

    # curl writes the --write-out line to stdout; errors to stderr
    if r.stdout.strip():
        print(r.stdout, end="")
    if r.stderr.strip():
        print(r.stderr, end="", file=sys.stderr)

    if r.returncode != 0:
        ok = False
        print(f"[dl] ERROR: {tag}: curl exit={r.returncode}", file=sys.stderr)
        try:
            os.remove(tmp_path)
        except FileNotFoundError:
            pass
        continue

    try:
        os.replace(tmp_path, out_path)
    except Exception as e:
        ok = False
        print(f"[dl] ERROR: rename failed {tmp_path} -> {out_path}: {e}", file=sys.stderr)
        try:
            os.remove(tmp_path)
        except FileNotFoundError:
            pass
        continue

    dt = max(0.001, time.time() - t0)
    size = os.path.getsize(out_path)
    print(f"[dl] saved: {out_path} ({size} bytes) wall_time={dt:.3f}s")

if seen == 0:
    print("[dl] No usable entries (file may be comments-only).")
    raise SystemExit(0)

print("[dl] Done.")
raise SystemExit(0 if ok else 1)
PY
