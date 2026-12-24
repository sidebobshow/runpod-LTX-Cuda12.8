#!/usr/bin/env bash
set -euo pipefail

# workflows-autopush.sh
#
# Runs once (e.g., from start.sh) and pushes all workflow JSONs to your private GitHub repo.
# - Uses PAT from env var GITHUB_KEY (store it as a Runpod Secret).
# - Clones the repo locally on first run (creates .git metadata).
# - Copies *.json from your workflows folder into the repo root (no subfolder).
# - Commits only if something changed.
# - Sends an ntfy message ONLY on failure (optional but recommended).
#
# Expected env:
#   GITHUB_KEY (required)  - fine-grained PAT with Contents: read/write to workflows-backup
# Optional env:
#   NTFY_TOPIC (default: runpodservertimer)  - for failure notifications only

# ---- config ----
REPO_URL="https://github.com/sidebobshow/workflows-backup.git"
BRANCH="main"

SRC_DIR="/workspace/user/default/workflows"
DEST_DIR="/workspace/workflows-backup"   # local clone lives here

NTFY_TOPIC="${NTFY_TOPIC:-runpodservertimer}"
LOG_FILE="/workspace/runpod-slim/logs/workflows-autopush.log"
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
  ntfy_fail "[workflows-autopush] ERROR: $msg"
  exit 0  # never fail startup; just stop this backup attempt
}

# ---- sanity checks ----
: "${GITHUB_KEY:?GITHUB_KEY is not set (set it as a Runpod Secret env var)}"

[[ -d "$SRC_DIR" ]] || fail "Source workflows dir not found: $SRC_DIR"

# never prompt for credentials
export GIT_TERMINAL_PROMPT=0

# GIT_ASKPASS helper so token isn't embedded in the remote URL or echoed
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
trap 'rm -f "$ASKPASS" 2>/dev/null || true' EXIT

log "starting backup: src=$SRC_DIR dest=$DEST_DIR repo=$REPO_URL branch=$BRANCH"

# ---- clone if needed ----
if [[ ! -d "$DEST_DIR/.git" ]]; then
  log "cloning repo (first run)"
  rm -rf "$DEST_DIR"
  #git clone --branch "$BRANCH" "$REPO_URL" "$DEST_DIR" >>"$LOG_FILE" 2>&1 \
  git clone "$REPO_URL" "$DEST_DIR" >>"$LOG_FILE" 2>&1 \

    || fail "git clone failed (auth/repo/branch?)"
fi

cd "$DEST_DIR"

# ---- update local copy (best-effort) ----
git pull origin "$BRANCH" >>"$LOG_FILE" 2>&1 || log "warn: git pull failed (continuing)"

# ---- copy workflows into repo root (copy-only; does NOT delete missing files) ----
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
