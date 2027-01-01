#!/usr/bin/env bash
# Sync upstream main into this fork without touching the caller's worktree.
#
# FORK_RULES.md: two things hold after every sync and no instruction overrides them — the fork
# stays current with upstream (`quer3q/ps5-dump-forge`) and a current ARM64 (`arm64-v8a`) APK
# still builds. So this script, in one pass:
#
#   1. fetches upstream main and the target branch (default: main);
#   2. merges upstream into a temporary worktree (no force-push, never a foreign merge base);
#   3. reconciles the Android entry point: the fork's `app/src-tauri/src/lib.rs` is upstream's
#      `main.rs` shell plus the Android/desktop split, so upstream's changes to `main.rs`
#      (base = `main.rs` at the SHA in `app/src-tauri/src/lib.rs.upstream-base`) are three-way
#      merged into `lib.rs`, while `main.rs` stays the shim that calls `run()`;
#   4. aligns the version everywhere (`scripts/align-version.py`), formats if cargo is present,
#      and checks the versions and the IPC surface (`scripts/check-entrypoint.py`);
#   5. builds the frontend, and with VALIDATE_ANDROID=true builds and verifies the ARM64 APK
#      (`scripts/release-android.sh`) before anything is pushed — a sync that would break the
#      APK is refused, leaving the remote branch unchanged;
#   6. pushes TARGET_REF with a normal push, only if the branch has not moved meanwhile.
#
# Environment:
#   UPSTREAM_REPO=quer3q/ps5-dump-forge   (owner/repo)
#   UPSTREAM_URL=<git url>                optional mirror of UPSTREAM_REPO
#   TARGET_REF=main                       branch to update
#   PUSH=false                            true: push the validated result
#   VALIDATE_ANDROID=false                true: build + verify the ARM64 APK before pushing
#   FORCE=false                           true: reconcile/align/validate even when current
#
# Writes has_update, target_sha, upstream_sha, merge_sha and pushed to stdout and, when set, to
# $GITHUB_OUTPUT.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

UPSTREAM_REPO=${UPSTREAM_REPO:-quer3q/ps5-dump-forge}
UPSTREAM_URL=${UPSTREAM_URL:-https://github.com/${UPSTREAM_REPO}.git}
TARGET_REF=${TARGET_REF:-main}
PUSH=${PUSH:-false}
VALIDATE_ANDROID=${VALIDATE_ANDROID:-false}
FORCE=${FORCE:-false}
OUTPUT_FILE=${GITHUB_OUTPUT:-}

MAIN_RS=app/src-tauri/src/main.rs
LIB_RS=app/src-tauri/src/lib.rs
BASE_FILE=app/src-tauri/src/lib.rs.upstream-base

fail() {
  printf '::error::%s\n' "$*" >&2
  exit 1
}

emit() {
  printf '%s=%s\n' "$1" "$2"
  if [[ -n "$OUTPUT_FILE" ]]; then
    printf '%s=%s\n' "$1" "$2" >> "$OUTPUT_FILE"
  fi
}

[[ "$UPSTREAM_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
  || fail "Invalid UPSTREAM_REPO: $UPSTREAM_REPO"
git check-ref-format --branch "$TARGET_REF" >/dev/null 2>&1 \
  || fail "Invalid TARGET_REF: $TARGET_REF"
[[ "$PUSH" == true || "$PUSH" == false ]] || fail "PUSH must be true or false"
[[ "$VALIDATE_ANDROID" == true || "$VALIDATE_ANDROID" == false ]] \
  || fail "VALIDATE_ANDROID must be true or false"
[[ "$FORCE" == true || "$FORCE" == false ]] || fail "FORCE must be true or false"
[[ -z "$(git status --porcelain --untracked-files=no)" ]] \
  || fail "The checkout has tracked changes; commit or stash them before syncing."

if git remote get-url upstream >/dev/null 2>&1; then
  git remote set-url upstream "$UPSTREAM_URL"
else
  git remote add upstream "$UPSTREAM_URL"
fi

# Fetch branch heads only: upstream's tags are not imported into the fork.
git fetch --no-tags origin "+refs/heads/${TARGET_REF}:refs/remotes/origin/${TARGET_REF}"
git fetch --no-tags upstream "+refs/heads/main:refs/remotes/upstream/main"
target_sha=$(git rev-parse --verify "refs/remotes/origin/${TARGET_REF}")
upstream_sha=$(git rev-parse --verify refs/remotes/upstream/main)
emit target_sha "$target_sha"
emit upstream_sha "$upstream_sha"

base_sha=$(git show "${target_sha}:${BASE_FILE}" 2>/dev/null | tr -d '[:space:]') \
  || fail "Missing $BASE_FILE at $TARGET_REF; record the upstream SHA its lib.rs was derived from."
base_sha=${base_sha,,}
[[ "$base_sha" =~ ^[0-9a-f]{40}$ ]] || fail "Invalid upstream base SHA in $BASE_FILE: $base_sha"
if ! git cat-file -e "${base_sha}^{commit}" 2>/dev/null; then
  git fetch --no-tags upstream "$base_sha" \
    || fail "Cannot fetch the recorded upstream base $base_sha."
fi
git merge-base --is-ancestor "$base_sha" "$target_sha" \
  || fail "The recorded upstream base is not an ancestor of $TARGET_REF; refusing to guess a merge base."
git cat-file -e "${upstream_sha}:${LIB_RS}" 2>/dev/null \
  && fail "Upstream now ships $LIB_RS; refusing to overwrite the fork's Android entry point."

upstream_contained=false
if git merge-base --is-ancestor "$upstream_sha" "$target_sha"; then
  upstream_contained=true
fi

need_merge=false
[[ "$upstream_contained" == false ]] && need_merge=true
need_reconcile=false
[[ "$base_sha" != "$upstream_sha" ]] && need_reconcile=true

if [[ "$need_merge" == false && "$need_reconcile" == false && "$FORCE" != true ]]; then
  emit has_update false
  emit merge_sha "$target_sha"
  emit pushed false
  printf 'Upstream %s and the Android entry point are already synchronized with %s.\n' \
    "$upstream_sha" "$TARGET_REF"
  exit 0
fi
emit has_update true
if [[ "$need_merge" == true ]] && ! git merge-base "$target_sha" "$upstream_sha" >/dev/null; then
  fail "Upstream and $TARGET_REF share no merge base; refusing an unrelated-history merge."
fi

worktree=$(mktemp -d "${TMPDIR:-/tmp}/forge-upstream-sync.XXXXXX")
rmdir "$worktree"
tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/forge-upstream-sync-files.XXXXXX")
cleanup() {
  cd "$ROOT" || true
  [[ -n "${worktree:-}" ]] && git worktree remove --force "$worktree" >/dev/null 2>&1 || true
  [[ -n "${tmp_dir:-}" ]] && rm -rf "$tmp_dir" || true
}
trap cleanup EXIT

git worktree add --detach "$worktree" "$target_sha" >/dev/null
cd "$worktree"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

git show "${base_sha}:${MAIN_RS}" > "$tmp_dir/base-main.rs" \
  || fail "Cannot read $MAIN_RS at the recorded base $base_sha."
cp "$LIB_RS" "$tmp_dir/current-lib.rs"

merging=false
if [[ "$need_merge" == true ]]; then
  if git merge --no-commit --no-edit "$upstream_sha" >/dev/null 2>&1; then
    merging=true
  else
    conflicts=$(git diff --name-only --diff-filter=U | paste -sd, -)
    others=$(git diff --name-only --diff-filter=U | grep -vxF "$MAIN_RS" || true)
    if [[ -n "$others" ]]; then
      git merge --abort || true
      fail "Upstream merge conflicted outside $MAIN_RS: ${conflicts}. Resolve those files in a reviewable change, then sync again."
    fi
    # The fork's main.rs is a shim: keep it; the shell changes are reconciled into lib.rs below.
    git checkout --ours -- "$MAIN_RS"
    git add -- "$MAIN_RS"
    merging=true
    printf 'Resolved the main.rs conflict by keeping the fork shim; reconciling into %s.\n' "$LIB_RS"
  fi
fi

git show "${upstream_sha}:${MAIN_RS}" > "$tmp_dir/new-main.rs" \
  || fail "Upstream removed $MAIN_RS; refusing to guess the Android reconciliation."

# The desktop binary stays a shim: GitHub's own "Sync fork" can leave upstream's shell in main.rs,
# which would duplicate every command in lib.rs.
if ! grep -q 'ps5_dump_forge_gui_lib::run()' "$MAIN_RS" || [[ $(wc -l < "$MAIN_RS") -gt 20 ]]; then
  cat > "$MAIN_RS" <<'RS'
//! Desktop binary entry point; mobile targets enter `ps5_dump_forge_gui_lib::run` directly.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    ps5_dump_forge_gui_lib::run();
}
RS
  printf 'Restored %s as the desktop shim (upstream shell stays in %s).\n' "$MAIN_RS" "$LIB_RS"
fi

# Three-way merge: base = upstream main.rs at the recorded SHA, ours = fork lib.rs,
# theirs = upstream main.rs now. Exit status is the number of conflicts; never commit markers.
set +e
git merge-file -p "$tmp_dir/current-lib.rs" "$tmp_dir/base-main.rs" "$tmp_dir/new-main.rs" \
  > "$tmp_dir/reconciled-lib.rs"
merge_file_status=$?
set -e
if [[ $merge_file_status -ne 0 ]]; then
  git merge --abort >/dev/null 2>&1 || true
  fail "Android entry point reconciliation conflicted in $LIB_RS; $TARGET_REF was not changed. Resolve the overlap by hand, then sync again."
fi
if ! cmp -s "$tmp_dir/reconciled-lib.rs" "$LIB_RS"; then
  cp "$tmp_dir/reconciled-lib.rs" "$LIB_RS"
  printf 'Reconciled %s with upstream %s.\n' "$LIB_RS" "${upstream_sha:0:12}"
fi
printf '%s\n' "$upstream_sha" > "$BASE_FILE"

# Versions: Cargo.toml is the source; every other place a build reads follows it.
python3 scripts/align-version.py

# Format when cargo is installed (CI has the pinned toolchain); keeps the merge fmt-clean.
if command -v cargo >/dev/null 2>&1; then
  cargo fmt --all
fi

bash scripts/check-versions.sh
python3 scripts/check-entrypoint.py
if git grep -nE '^(<<<<<<<|=======|>>>>>>>)' -- . >/dev/null 2>&1; then
  git grep -nE '^(<<<<<<<|=======|>>>>>>>)' -- . | head -20 >&2
  fail "Conflict markers are left in the merged tree; nothing is pushed."
fi
git add -A
git diff --cached --check || fail "Whitespace errors in the merged tree; nothing is pushed."

if [[ "$merging" == true ]]; then
  git commit --no-edit --quiet
else
  git commit --quiet -m "Reconcile Android entry point with upstream ${upstream_sha:0:12}"
fi
merge_sha=$(git rev-parse HEAD)

# The fork's own frontend must build (tsc + vite; also what tauri-build embeds).
[[ -f app/package.json ]] && (cd app && npm ci --no-audit --no-fund >/dev/null && npm run build >/dev/null)

# FORK_RULES.md: the ARM64 APK is the red line, so it is built and verified before the push.
if [[ "$VALIDATE_ANDROID" == true ]]; then
  [[ -n "${ANDROID_HOME:-}" ]] || fail "VALIDATE_ANDROID=true needs ANDROID_HOME."
  [[ -n "${ANDROID_NDK_HOME:-}" ]] || fail "VALIDATE_ANDROID=true needs ANDROID_NDK_HOME."
  echo "=== Building and verifying the ARM64 APK for the merged tree before pushing ==="
  scripts/release-android.sh
fi

[[ -z "$(git status --porcelain --untracked-files=no)" ]] \
  || fail "Validation changed tracked files; refusing to push an unreviewed result."

# A normal push is the last race check: refuse if the branch moved while validating.
cd "$ROOT"
git fetch --no-tags origin "+refs/heads/${TARGET_REF}:refs/remotes/origin/${TARGET_REF}"
latest_target=$(git rev-parse --verify "refs/remotes/origin/${TARGET_REF}")
[[ "$latest_target" == "$target_sha" ]] \
  || fail "$TARGET_REF moved to $latest_target during validation; nothing was pushed. Run the sync again."

pushed=false
if [[ "$PUSH" == true && "$merge_sha" != "$target_sha" ]]; then
  git -C "$worktree" push origin "HEAD:refs/heads/${TARGET_REF}"
  pushed=true
fi

emit merge_sha "$merge_sha"
emit pushed "$pushed"
printf 'Sync validated: target=%s upstream=%s base=%s merge=%s pushed=%s\n' \
  "$target_sha" "$upstream_sha" "$base_sha" "$merge_sha" "$pushed"
