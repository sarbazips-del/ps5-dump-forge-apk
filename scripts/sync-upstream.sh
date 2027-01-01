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
#   4. aligns the version everywhere (`scripts/align-version.py`), keeps `@tauri-apps/*` on the
#      Rust tauri minor (`scripts/align-tauri-npm.py`), formats if cargo is present, and checks
#      the versions and the IPC surface (`scripts/check-entrypoint.py`);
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

# Union-merge one conflicted file from its index stages (1 base, 2 ours, 3 theirs); fails when any
# side is missing or markers would remain, so the caller can fall back to refusing the sync.
merge_file_union() {
  local file=$1 out=$tmp_dir/union.out
  for stage in 1 2 3; do
    git show ":${stage}:${file}" > "$tmp_dir/stage${stage}" 2>/dev/null || return 1
  done
  git merge-file --union -p "$tmp_dir/stage2" "$tmp_dir/stage1" "$tmp_dir/stage3" > "$out" 2>/dev/null \
    || return 1
  grep -qE '^(<<<<<<<|=======|>>>>>>>)' "$out" && return 1
  cp "$out" "$file"
  return 0
}

git worktree add --detach "$worktree" "$target_sha" >/dev/null
cd "$worktree"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

git show "${base_sha}:${MAIN_RS}" > "$tmp_dir/base-main.rs" \
  || fail "Cannot read $MAIN_RS at the recorded base $base_sha."
cp "$LIB_RS" "$tmp_dir/current-lib.rs"

# Files whose fork version is the truth on a conflict (fork rules): the workflows and scripts
# that build the ARM64 APK, and the reports. Everything else must merge or wait for a human.
KEEP_OURS=(
  "$MAIN_RS"
  .github/workflows/android.yml
  .github/workflows/release.yml
  .github/workflows/upstream-sync.yml
  scripts/release-android.sh
  ENGINE_UPGRADE_REPORT.md
  ENGINE_UPGRADE_STATUS.html
  BACKUP_PROMPT.md
)

merging=false
if [[ "$need_merge" == true ]]; then
  if git merge --no-commit --no-edit "$upstream_sha" >/dev/null 2>&1; then
    merging=true
  else
    kept=()
    unhandled=()
    while IFS= read -r file; do
      [[ -z "$file" ]] && continue
      keep=false
      for owned in "${KEEP_OURS[@]}"; do
        [[ "$file" == "$owned" ]] && keep=true
      done
      if [[ "$keep" == true && -f "$file" ]]; then
        git checkout --ours -- "$file"
        git add -- "$file"
        kept+=("$file")
        continue
      fi
      # Documentation prose: a union merge keeps both sides' additions (a platform table row,
      # a release note) instead of dropping the fork's Android section or upstream's text.
      case "$file" in
        README.md|README.*.md|AGENTS.md|DESIGN.md|THIRD-PARTY-NOTICES.md|docs/*.md|ps5/README.md)
          if merge_file_union "$file"; then
            git add -- "$file"
            kept+=("$file")
            continue
          fi
          ;;
      esac
      unhandled+=("$file")
    done < <(git diff --name-only --diff-filter=U)
    if (( ${#unhandled[@]} > 0 )); then
      git merge --abort || true
      fail "Upstream merge conflicted in files the fork does not own: ${unhandled[*]}. Resolve them by hand, then sync again."
    fi
    merging=true
    printf 'Kept the fork version of: %s\n' "${kept[*]}"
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

# The npm Tauri packages must stay on the Rust tauri minor (the Android build hard-fails when
# the CLI is ahead of the crate).
python3 scripts/align-tauri-npm.py

# Format when cargo is installed (CI has the pinned toolchain); keeps the merge fmt-clean.
if command -v cargo >/dev/null 2>&1; then
  cargo fmt --all
  # --locked is what CI always builds with, so a lock that no longer resolves is a failed sync.
  # An offline update only adds/removes what the merged manifests changed; it never upgrades.
  if ! cargo metadata --locked --format-version 1 >/dev/null 2>&1; then
    printf 'Cargo.lock does not match the merged manifests; resolving offline.\n'
    cargo update --workspace --offline || cargo generate-lockfile --offline
  fi
  cargo metadata --locked --format-version 1 >/dev/null \
    || fail "Cargo.lock still does not resolve after the merge; nothing is pushed."
fi

bash scripts/check-versions.sh
python3 scripts/check-entrypoint.py --repair
python3 scripts/check-entrypoint.py

# FORK_RULES.md: the fork's own build inputs must still be there after the merge.
for required in \
  .github/workflows/android.yml \
  .github/workflows/release.yml \
  scripts/release-android.sh \
  app/src-tauri/android-overlay/patch-android-project.py \
  app/src-tauri/src/android.rs \
  app/src-tauri/tauri.android.conf.json \
  app/src-tauri/src/lib.rs.upstream-base; do
  [[ -e "$required" ]] || fail "The merge dropped a file the ARM64 APK build needs: $required"
done
grep -q 'tauri::mobile_entry_point' "$LIB_RS" \
  || fail "lib.rs lost the mobile entry point; the APK would not build."
grep -q 'arm64-v8a' scripts/release-android.sh \
  || fail "scripts/release-android.sh lost its arm64-v8a verification."
[[ -n "$(ls vendor/patches/00*.patch 2>/dev/null)" ]] \
  || fail "vendor/patches is empty: the fork's license/FPKG patch series is missing."

if git grep -nE '^(<<<<<<<|=======|>>>>>>>)' -- . >/dev/null 2>&1; then
  git grep -nE '^(<<<<<<<|=======|>>>>>>>)' -- . | head -20 >&2
  fail "Conflict markers are left in the merged tree; nothing is pushed."
fi
git add -A
git diff --cached --check || fail "Whitespace errors in the merged tree; nothing is pushed."

if [[ "$merging" == true ]]; then
  # A --no-commit merge that landed on the same tree (a FORCE rerun, an upstream commit that
  # changed only ignored files) still needs its merge commit so the upstream SHA is recorded.
  if ! git diff --cached --quiet || [[ -f "$(git rev-parse --git-path MERGE_HEAD)" ]]; then
    git commit --no-edit --quiet
  fi
  merge_sha=$(git rev-parse HEAD)
elif ! git diff --cached --quiet; then
  git commit --quiet -m "Reconcile Android entry point with upstream ${upstream_sha:0:12}"
  merge_sha=$(git rev-parse HEAD)
else
  merge_sha=$(git rev-parse HEAD)
fi

# The fork's own frontend must build (tsc + vite; also what tauri-build embeds).
[[ -f app/package.json ]] && (cd app && npm ci --no-audit --no-fund >/dev/null && npm run build >/dev/null)

# FORK_RULES.md: the ARM64 APK is the red line, so it is built and verified before the push.
if [[ "$VALIDATE_ANDROID" == true ]]; then
  [[ -n "${ANDROID_HOME:-}" ]] || fail "VALIDATE_ANDROID=true needs ANDROID_HOME."
  [[ -n "${ANDROID_NDK_HOME:-}" ]] || fail "VALIDATE_ANDROID=true needs ANDROID_NDK_HOME."
  echo "=== Building and verifying the ARM64 APK for the merged tree before pushing ==="
  scripts/release-android.sh
  # The build ran in the temporary worktree; the caller's dist/ is where a workflow uploads it.
  mkdir -p "$ROOT/dist"
  cp -f dist/ps5-dump-forge-*-android-arm64.apk dist/ps5-dump-forge-*-android-arm64.apk.sha256 \
    "$ROOT/dist/"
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
