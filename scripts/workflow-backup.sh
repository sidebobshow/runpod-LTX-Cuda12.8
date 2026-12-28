#!/usr/bin/env bash
set -euo pipefail

# workflow-backup.sh
#
# Push all workflow JSONs to a private GitHub repo using a PAT in env var GITHUB_KEY.
# Designed to be safe to run repeatedly (startup + timer).
#
# Key behavior:
# - clone into container disk (/opt/...) so git can chmod files (some /workspace mounts can't)
# - copy-only: does NOT delete files in the repo if you delete locally
# - commits only when changes exist
# - never fails pod startup (on error, logs + optional ntfy, then exits 0)

# ---- config ----
REPO_URL="https://github.com/sidebobshow/workflows-backup.git"
BRANCH="main"

SRC_DIR="/workspace/user/default/workflows"
DEST_DIR="/opt/runpod-slim/workflows-backup"

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="/workspace/runpod-slim/logs/workflows-autopush.log"
LOCK_DIR="/tmp/workflow-backup.lock"

mkdir -p "$(dirname "$LOG_FILE")"

# ---- helpers ----
ts() { date -u "+%Y-%m-%d %H:%M:%SZ"; }
log() { echo "[$(ts)] $*" | tee -a "$LOG_FILE"; }

ntfy_fail() {
  local msg="$1"
  command -v curl >/dev/null 2>&1 || return 0
  curl -fsS -m 5 -d "$msg" "https://ntfy.sh/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

fail() {
  local msg="$1"
  log "ERROR: $msg"
  ntfy_fail "[workflow-backup] ERROR: $msg"
  exit 0
}

# ---- lock (prevents overlapping runs) ----
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  log "lock: another workflow-backup.sh is already running; exiting"
  exit 0
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

# ---- sanity checks ----
: "${GITHUB_KEY:?GITHUB_KEY is not set (set it as a Runpod Secret env var)}"
[[ -d "$SRC_DIR" ]] || fail "Source workflows dir not found: $SRC_DIR"

export GIT_TERMINAL_PROMPT=0

# Askpass so token isn't embedded in URL/printed
ASKPASS="/tmp/git-askpass.$$"
cat > "$ASKPASS" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  *Username*) echo "x-access-token" ;;
  *Password*) echo "$GITHUB_KEY" ;;
  *) echo "" ;;
esac
EOF
chmod 700 "$ASKPASS"
export GIT_ASKPASS="$ASKPASS"
trap 'rm -f "$ASKPASS" 2>/dev/null || true; rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

log "starting backup: src=$SRC_DIR dest=$DEST_DIR repo=$REPO_URL branch=$BRANCH"

# ---- clone if needed ----
if [[ ! -d "$DEST_DIR/.git" ]]; then
  log "cloning repo (first run on this container disk)"
  rm -rf "$DEST_DIR"
  git clone "$REPO_URL" "$DEST_DIR" >>"$LOG_FILE" 2>&1 \
    || fail "git clone failed; see $LOG_FILE"
fi

cd "$DEST_DIR"

# ---- update local copy (best-effort) ----
# This can fail on first run if remote branch doesn't exist yet, or transient network issues.
if ! git pull origin "$BRANCH" >>"$LOG_FILE" 2>&1; then
  log "note: git pull failed (often harmless on first run); continuing"
fi

# ---- copy workflows into repo root (copy-only) ----
shopt -s nullglob
jsons=( "$SRC_DIR"/*.json )
if (( ${#jsons[@]} == 0 )); then
  log "no *.json found in $SRC_DIR (nothing to push)"
  exit 0
fi

log "copying ${#jsons[@]} workflow json(s) into repo root"
cp -f "${jsons[@]}" "$DEST_DIR/" >>"$LOG_FILE" 2>&1 || fail "copy failed"

# ---- commit only if changed ----
git add -A >>"$LOG_FILE" 2>&1 || fail "git add failed"

if git diff --cached --quiet; then
  log "no changes detected; nothing to commit"
  exit 0
fi

git config user.name  "${GIT_USER_NAME:-runpod-autopush}"  >>"$LOG_FILE" 2>&1 || true
git config user.email "${GIT_USER_EMAIL:-runpod-autopush@local}" >>"$LOG_FILE" 2>&1 || true

msg="autosave $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "committing: $msg"
git commit -m "$msg" >>"$LOG_FILE" 2>&1 || fail "git commit failed"

log "pushing"
git push origin "$BRANCH" >>"$LOG_FILE" 2>&1 || fail "git push failed"

log "backup complete"
exit 0
