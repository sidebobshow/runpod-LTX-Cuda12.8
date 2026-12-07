#!/usr/bin/env bash
set -euo pipefail

# download-optional-assets.sh
#
# Non-interactive:
#   download-optional-assets.sh <list-filename> [/opt/runpod-slim/ComfyUI/models]
#     -> reads /opt/runpod-slim/asset-lists/<list-filename>
#
# Interactive (no args):
#   download-optional-assets.sh
#     -> menu from:
#          /opt/runpod-slim/asset-lists/model-list-optional.txt
#          /opt/runpod-slim/asset-lists/lora-list-optional.txt
#        and downloads the selected single item
#
# Line formats (same as your download-assets.sh):
# HF:
#   hf  owner/repo  local_name  local_subfolder  path_in_repo
# CV:
#   cv  name        local_name  local_subfolder  modelId  fileId
#
# Fixes vs prior version:
# - Interactive prompt reads from /dev/tty (prevents EOFError even if stdin is odd)
# - Menu displays "repo/name :: local_name"

ASSET_LISTS_DIR="/opt/runpod-slim/asset-lists"
OPTIONAL_MODEL_LIST="${ASSET_LISTS_DIR}/model-list-optional.txt"
OPTIONAL_LORA_LIST="${ASSET_LISTS_DIR}/lora-list-optional.txt"

LIST_NAME="${1:-}"
MODELS_ROOT="${2:-/opt/runpod-slim/ComfyUI/models}"

mkdir -p "$MODELS_ROOT"

python3 - "$LIST_NAME" "$ASSET_LISTS_DIR" "$OPTIONAL_MODEL_LIST" "$OPTIONAL_LORA_LIST" "$MODELS_ROOT" <<'PY'
import sys, os, shlex, subprocess, time, math
from urllib.parse import quote

list_name         = sys.argv[1]  # may be empty
asset_lists_dir   = sys.argv[2]
opt_model_path    = sys.argv[3]
opt_lora_path     = sys.argv[4]
models_root       = sys.argv[5]

DEFAULT_EST_BPS = int(os.environ.get("DL_EST_BPS", "80000000"))
last_speed_bps = None

def fmt_bytes(n):
    if n is None: return "unknown"
    n = float(n)
    for unit in ["B","KiB","MiB","GiB","TiB"]:
        if n < 1024 or unit == "TiB":
            return f"{n:.1f}{unit}" if unit != "B" else f"{int(n)}B"
        n /= 1024

def fmt_eta(seconds):
    if seconds is None or seconds == math.inf: return "unknown"
    seconds = int(max(0, seconds))
    m, s = divmod(seconds, 60)
    h, m = divmod(m, 60)
    if h: return f"{h}h{m:02d}m"
    if m: return f"{m}m{s:02d}s"
    return f"{s}s"

def head_content_length(url, headers):
    cmd = ["curl", "-sSIL", "-L"] + headers + [url]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        return None
    cl = None
    for line in r.stdout.splitlines():
        if line.lower().startswith("content-length:"):
            try:
                cl = int(line.split(":", 1)[1].strip())
            except ValueError:
                pass
    return cl

def curl_download(url, headers, dest_path, tag):
    global last_speed_bps

    size_bytes = head_content_length(url, headers)
    est_bps = last_speed_bps or DEFAULT_EST_BPS
    est_eta = (size_bytes / est_bps) if (size_bytes and est_bps > 0) else None

    print(f"[dl] {tag} -> {dest_path}")
    print(f"[dl] size={fmt_bytes(size_bytes)} est_speed={fmt_bytes(est_bps)}/s est_time={fmt_eta(est_eta)}")

    tmp_path = dest_path + ".part"
    t0 = time.time()

    cmd = ["curl", "-fL", "-C", "-", "--silent", "--show-error",
           "--write-out", " done_http=%{http_code} bytes=%{size_download} time=%{time_total}s speed=%{speed_download}B/s\n",
           "-o", tmp_path] + headers + [url]

    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    while True:
        ret = p.poll()
        if ret is not None:
            break
        try:
            cur = os.path.getsize(tmp_path)
            print(f"[dl] progress: {os.path.basename(dest_path)} {fmt_bytes(cur)}/{fmt_bytes(size_bytes)}")
        except FileNotFoundError:
            pass
        time.sleep(5)

    out, err = p.communicate()
    if out.strip():
        print(out, end="")
    if err.strip():
        print(err, end="", file=sys.stderr)

    if ret != 0:
        print(f"[dl] ERROR: {tag}: curl exit={ret}", file=sys.stderr)
        try: os.remove(tmp_path)
        except FileNotFoundError: pass
        return False

    os.replace(tmp_path, dest_path)
    last_speed_bps = os.path.getsize(dest_path) / max(0.001, (time.time() - t0))
    return True

def parse_list_file(path):
    items = []
    if not os.path.exists(path) or os.path.getsize(path) == 0:
        return items
    with open(path, "r", encoding="utf-8", errors="ignore") as f:
        for raw in f:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            hash_pos = line.find(" #")
            if hash_pos != -1:
                line = line[:hash_pos].rstrip()
                if not line:
                    continue
            parts = shlex.split(line)
            items.append((parts, raw))
    return items

def entry_to_job(parts):
    """
    Returns (display, local_name, subfolder, url, headers, tag) or None.
    Formats:
      hf repo_id local_name subfolder repo_path
      cv name local_name subfolder modelId fileId
    """
    if not parts:
        return None
    src = parts[0].lower()

    if src == "hf":
        if len(parts) < 5:
            return None
        repo_id, local_name, subfolder, repo_path = parts[1], parts[2], parts[3], parts[4]
        url = f"https://huggingface.co/{repo_id}/resolve/main/{quote(repo_path)}"
        token = os.environ.get("HF_TOKEN")
        headers = ["-H", f"Authorization: Bearer {token}"] if token else []
        tag = f"hf {repo_id}:{repo_path}"
        display = f"{repo_id} :: {local_name}"
        return display, local_name, subfolder, url, headers, tag

    if src == "cv":
        if len(parts) < 6:
            return None
        name, local_name, subfolder, model_id, file_id = parts[1], parts[2], parts[3], parts[4], parts[5]
        url = f"https://civitai.red/api/download/models/{model_id}?fileId={file_id}"
        key = os.environ.get("CIVITAI_API_KEY")
        headers = ["-H", f"Authorization: Bearer {key}"] if key else []
        tag = f"civitai model={model_id} file={file_id}"
        display = f"{name} :: {local_name}"
        return display, local_name, subfolder, url, headers, tag

    return None

def download_entry(parts):
    job = entry_to_job(parts)
    if job is None:
        print(f"[dl] Skipping invalid entry: {parts!r}", file=sys.stderr)
        return False

    _display, local_name, subfolder, url, headers, tag = job
    out_dir = os.path.join(models_root, subfolder)
    os.makedirs(out_dir, exist_ok=True)
    out_path = os.path.join(out_dir, local_name)

    if os.path.exists(out_path):
        print(f"[dl] Exists, skipping: {out_path}")
        return True

    return curl_download(url, headers, out_path, tag)

# ----- Mode selection -----
if list_name:
    list_path = os.path.join(asset_lists_dir, list_name)
    if not os.path.exists(list_path):
        print(f"[dl] List file not found: {list_path}", file=sys.stderr)
        raise SystemExit(0)
    if os.path.getsize(list_path) == 0:
        print(f"[dl] List file empty: {list_path}", file=sys.stderr)
        raise SystemExit(0)

    print(f"[dl] Using list: {list_path}")
    ok = True
    for parts, _raw in parse_list_file(list_path):
        ok = download_entry(parts) and ok
    print("[dl] Done.")
    raise SystemExit(0 if ok else 1)

# Interactive: build menu from optional lists
items = parse_list_file(opt_model_path) + parse_list_file(opt_lora_path)
menu = []
for parts, _raw in items:
    job = entry_to_job(parts)
    if job is None:
        continue
    menu.append((job[0], parts))  # (display, parts)

if not menu:
    print("[dl] No optional items found (missing/empty optional list files).")
    raise SystemExit(0)

print("Choose an item to download:")
for idx, (display, _parts) in enumerate(menu, start=1):
    print(f"  {idx:3d}) {display}")

# Read selection from /dev/tty to avoid EOF issues
print("Enter number: ", end="", flush=True)
with open("/dev/tty", "r") as t:
    choice = t.readline().strip()

if not choice.isdigit():
    print("[dl] Invalid selection.", file=sys.stderr)
    raise SystemExit(2)

n = int(choice)
if n < 1 or n > len(menu):
    print("[dl] Selection out of range.", file=sys.stderr)
    raise SystemExit(2)

ok = download_entry(menu[n-1][1])
print("[dl] Done.")
raise SystemExit(0 if ok else 1)
PY
