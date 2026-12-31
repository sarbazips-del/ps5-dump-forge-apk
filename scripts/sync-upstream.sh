#!/usr/bin/env bash
# Safely merge upstream main into a fork branch without touching the caller's worktree.
#
# Environment:
#   UPSTREAM_REPO=owner/repo       (default: quer3q/ps5-dump-forge)
#   UPSTREAM_URL=<git url>         (optional mirror; defaults to GitHub UPSTREAM_REPO)
#   TARGET_REF=main                (branch to update; default: main)
#   PUSH=true|false                (default: false; never uses force-push)
#   VALIDATE=true|false            (default: true)
#   VALIDATE_CARGO=true|false      (default: false; also run fmt and cargo check)
#   VALIDATE_ANDROID=true|false    (default: false; also build/verify the ARM64 APK)
#   FORCE_VALIDATE=true|false      (default: false; validate even when already synchronized)
#
# The desktop entry point (main.rs) follows upstream. The Android/library entry point (lib.rs)
# contains fork customizations, so it is reconciled with a three-way merge:
#
#   base    = main.rs at the last reconciled upstream SHA
#   current = the fork's customized lib.rs
#   other   = main.rs after merging the new upstream SHA
#
# The last reconciled SHA is tracked in app/src-tauri/src/lib.rs.upstream-base. This also lets a
# later run repair lib.rs after a native GitHub Sync fork merge, where upstream is already an
# ancestor but the Android entry point has not yet been reconciled. A conflict, a failed
# validation, or a concurrent update to TARGET_REF leaves the remote branch unchanged. No
# force-push, ours/theirs overwrite, or silent deletion of fork customizations is used.
# GITHUB_OUTPUT, when set, receives target_sha, upstream_sha, has_update, merge_sha, and pushed.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

UPSTREAM_REPO=${UPSTREAM_REPO:-quer3q/ps5-dump-forge}
UPSTREAM_URL=${UPSTREAM_URL:-https://github.com/${UPSTREAM_REPO}.git}
TARGET_REF=${TARGET_REF:-main}
PUSH=${PUSH:-false}
VALIDATE=${VALIDATE:-true}
VALIDATE_CARGO=${VALIDATE_CARGO:-false}
VALIDATE_ANDROID=${VALIDATE_ANDROID:-false}
FORCE_VALIDATE=${FORCE_VALIDATE:-false}
OUTPUT_FILE=${GITHUB_OUTPUT:-}
MAIN_PATH=app/src-tauri/src/main.rs
LIB_PATH=app/src-tauri/src/lib.rs
BASE_PATH=app/src-tauri/src/lib.rs.upstream-base
if [[ -n "$OUTPUT_FILE" && "$OUTPUT_FILE" != /* ]]; then
  OUTPUT_FILE="$ROOT/$OUTPUT_FILE"
fi

fail() {
  printf '::error::%s\n' "$*" >&2
  exit 1
}

emit() {
  local key=$1
  local value=$2
  printf '%s=%s\n' "$key" "$value"
  if [[ -n "$OUTPUT_FILE" ]]; then
    printf '%s=%s\n' "$key" "$value" >> "$OUTPUT_FILE"
  fi
}

[[ "$UPSTREAM_REPO" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
  || fail "Invalid UPSTREAM_REPO: $UPSTREAM_REPO"
git check-ref-format --branch "$TARGET_REF" >/dev/null 2>&1 \
  || fail "Invalid TARGET_REF: $TARGET_REF"
[[ "$PUSH" == true || "$PUSH" == false ]] || fail "PUSH must be true or false"
[[ "$VALIDATE" == true || "$VALIDATE" == false ]] || fail "VALIDATE must be true or false"
[[ "$VALIDATE_CARGO" == true || "$VALIDATE_CARGO" == false ]] \
  || fail "VALIDATE_CARGO must be true or false"
[[ "$VALIDATE_ANDROID" == true || "$VALIDATE_ANDROID" == false ]] \
  || fail "VALIDATE_ANDROID must be true or false"
[[ "$FORCE_VALIDATE" == true || "$FORCE_VALIDATE" == false ]] \
  || fail "FORCE_VALIDATE must be true or false"
[[ -z "$(git status --porcelain --untracked-files=no)" ]] \
  || fail "The checkout has tracked changes; commit or stash them before syncing."

worktree=
tmp_dir=
cleanup() {
  cd "$ROOT" || true
  if [[ -n "$worktree" ]]; then
    git worktree remove --force "$worktree" >/dev/null 2>&1 || true
  fi
  if [[ -n "$tmp_dir" ]]; then
    rm -rf "$tmp_dir"
  fi
}
trap cleanup EXIT

if git remote get-url upstream >/dev/null 2>&1; then
  git remote set-url upstream "$UPSTREAM_URL"
else
  git remote add upstream "$UPSTREAM_URL"
fi

# Fetch only branch heads. In particular, do not import upstream tags into the fork.
git fetch --no-tags origin "+refs/heads/${TARGET_REF}:refs/remotes/origin/${TARGET_REF}"
git fetch --no-tags upstream "+refs/heads/main:refs/remotes/upstream/main"
target_sha=$(git rev-parse --verify "refs/remotes/origin/${TARGET_REF}")
upstream_sha=$(git rev-parse --verify refs/remotes/upstream/main)
base_sha=$(git show "${target_sha}:${BASE_PATH}" 2>/dev/null | tr -d '[:space:]') \
  || fail "Missing $BASE_PATH at $TARGET_REF; establish the upstream base before running synchronization."
base_sha=${base_sha,,}
emit target_sha "$target_sha"
emit upstream_sha "$upstream_sha"

[[ "$base_sha" =~ ^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$ ]] \
  || fail "Invalid upstream base SHA in $BASE_PATH."
if ! git cat-file -e "${base_sha}^{commit}" 2>/dev/null; then
  git fetch --no-tags upstream "$base_sha" \
    || fail "Cannot fetch the recorded upstream base $base_sha."
fi
# A base from another history must never be used to silently discard changes.
git merge-base --is-ancestor "$base_sha" "$target_sha" 2>/dev/null \
  || fail "The recorded upstream base is not an ancestor of $TARGET_REF; refusing to guess a merge base."
if git cat-file -e "${upstream_sha}:${LIB_PATH}" 2>/dev/null; then
  fail "Upstream now has $LIB_PATH; refusing to overwrite the fork's Android entry point. Review this structural change first."
fi

upstream_contained=false
if git merge-base --is-ancestor "$upstream_sha" "$target_sha"; then
  upstream_contained=true
fi

# Nothing to do only when both Git ancestry and the Android reconciliation base are current.
# The second condition is important after GitHub's native Sync fork button.
if [[ "$upstream_contained" == true && "$base_sha" == "$upstream_sha" && "$FORCE_VALIDATE" != true ]]; then
  emit has_update false
  emit merge_sha "$target_sha"
  emit pushed false
  printf 'Upstream main %s and the Android entry point are already synchronized with %s; nothing to push.\n' \
    "$upstream_sha" "$TARGET_REF"
  exit 0
fi

if [[ "$upstream_contained" == false || "$base_sha" != "$upstream_sha" ]]; then
  emit has_update true
else
  # FORCE_VALIDATE can intentionally continue without an upstream delta.
  emit has_update false
fi
if [[ "$upstream_contained" == false ]] && ! git merge-base "$target_sha" "$upstream_sha" >/dev/null; then
  fail "Upstream and $TARGET_REF have no merge base; refusing to create an unrelated-history merge."
fi

worktree=$(mktemp -d "${TMPDIR:-/tmp}/forge-upstream-sync.XXXXXX")
rmdir "$worktree"
tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/forge-upstream-sync-files.XXXXXX")
git worktree add --detach "$worktree" "$target_sha"
cd "$worktree"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

# Save the exact source from which the customized Android file was last derived.
git show "${base_sha}:${MAIN_PATH}" > "$tmp_dir/base-main.rs" \
  || fail "Cannot read $MAIN_PATH at recorded base $base_sha."
cp "$LIB_PATH" "$tmp_dir/current-lib.rs"

amend_merge=false
if [[ "$upstream_contained" == false ]]; then
  if ! git merge --no-edit "$upstream_sha"; then
    conflicts=$(git diff --name-only --diff-filter=U | paste -sd, -)
    git merge --abort || true
    fail "Merge conflicted; $TARGET_REF was not changed. Conflicting files: ${conflicts:-unknown}. Resolve them in a reviewable change before syncing again."
  fi
  # A fast-forward has no merge commit to amend; never rewrite an upstream commit.
  if git rev-parse -q --verify HEAD^2 >/dev/null 2>&1; then
    amend_merge=true
  fi
fi

git show "HEAD:${MAIN_PATH}" > "$tmp_dir/new-main.rs" \
  || fail "Upstream removed $MAIN_PATH; refusing to guess the Android reconciliation."

# git merge-file returns 1 when conflicts are found. Never turn those markers into a commit.
set +e
git merge-file -p "$tmp_dir/current-lib.rs" "$tmp_dir/base-main.rs" "$tmp_dir/new-main.rs" \
  > "$tmp_dir/reconciled-lib.rs"
merge_file_status=$?
set -e
if [[ $merge_file_status -ne 0 ]]; then
  fail "Android entry-point reconciliation conflicted in $LIB_PATH; $TARGET_REF was not changed. Resolve the upstream/Android overlap in a reviewable change before syncing again."
fi
if ! cmp -s "$tmp_dir/reconciled-lib.rs" "$LIB_PATH"; then
  cp "$tmp_dir/reconciled-lib.rs" "$LIB_PATH"
fi
printf '%s\n' "$upstream_sha" > "$BASE_PATH"

# Textual merging is not enough: reject a result that dropped an upstream or native Android /
# diagnostic command, its invoke_handler registration, or its build/capability permission. This
# catches a stale entry point before anything is pushed.
command -v python3 >/dev/null 2>&1 || fail "python3 is required to validate Tauri entry points."
python3 - "$MAIN_PATH" "$LIB_PATH" <<'PY'
import json
import re
import sys
from pathlib import Path

main_path, lib_path = map(Path, sys.argv[1:])
fn_re = re.compile(r"\b(?:pub\s+)?(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)")

def commands(path: Path) -> set[str]:
    lines = path.read_text().splitlines()
    found: set[str] = set()
    for index, line in enumerate(lines):
        if not line.strip().startswith("#[tauri::command"):
            continue
        # Attributes such as #[allow(clippy::too_many_arguments)] may sit between the
        # Tauri attribute and the function. Only inspect the declaration immediately ahead.
        for candidate in lines[index + 1:index + 12]:
            if candidate.strip().startswith("#[tauri::command"):
                break
            match = fn_re.search(candidate)
            if match:
                found.add(match.group(1))
                break
    return found

def registrations(path: Path) -> set[str]:
    text = path.read_text()
    match = re.search(r"\.invoke_handler\(\s*tauri::generate_handler!\[(.*?)\]\s*\)", text, re.S)
    if not match:
        return set()
    body = re.sub(r"/\*.*?\*/|//[^\n]*", "", match.group(1), flags=re.S)
    return set(re.findall(r"(?:[A-Za-z_]\w*::)*([A-Za-z_]\w*)", body))

main_commands = commands(main_path)
lib_commands = commands(lib_path)
main_registered = registrations(main_path)
lib_registered = registrations(lib_path)
required_android = {
    "android_forget_saf_uri",
    "android_open_app_settings",
    "android_pick_file",
    "android_pick_folder",
    "android_request_all_files",
    "android_request_notifications",
    "android_storage_info",
    "diag_clear_logs",
    "diag_read_logs",
    "diag_share_logs",
    "diag_write_event",
}
problems: list[str] = []
missing_upstream = sorted(main_commands - lib_commands)
missing_android = sorted(required_android - lib_commands)
missing_upstream_handlers = sorted(main_registered - lib_registered)
unregistered_library = sorted(lib_commands - lib_registered)
if missing_upstream:
    problems.append("Android entry point is missing upstream commands: " + ", ".join(missing_upstream))
if missing_android:
    problems.append("Android entry point lost required commands: " + ", ".join(missing_android))
if missing_upstream_handlers:
    problems.append("Android invoke_handler is missing upstream registrations: " + ", ".join(missing_upstream_handlers))
if unregistered_library:
    problems.append("Android commands are not registered in invoke_handler: " + ", ".join(unregistered_library))
if not main_registered or not lib_registered:
    problems.append("Could not read both Tauri invoke_handler registration lists")

# A textual merge can retain a function while dropping its runtime registration or permission.
# The customized library, build-script manifest, and capability must describe the same IPC surface.
build_text = Path("app/src-tauri/build.rs").read_text()
build_match = re.search(r"const COMMANDS:\s*&\[&str\]\s*=\s*&\[(.*?)\];", build_text, re.S)
if not build_match:
    problems.append("Could not read the COMMANDS manifest in app/src-tauri/build.rs")
    build_commands: set[str] = set()
else:
    build_body = re.sub(r"/\*.*?\*/|//[^\n]*", "", build_match.group(1), flags=re.S)
    build_commands = set(re.findall(r'"([A-Za-z_]\w*)"', build_body))
    missing_build = sorted(lib_registered - build_commands)
    stale_build = sorted(build_commands - lib_registered)
    if missing_build:
        problems.append("build.rs COMMANDS is missing registrations: " + ", ".join(missing_build))
    if stale_build:
        problems.append("build.rs COMMANDS has stale entries: " + ", ".join(stale_build))

capability = json.loads(Path("app/src-tauri/capabilities/default.json").read_text())
capability_commands = {
    permission[len("allow-"):].replace("-", "_")
    for permission in capability.get("permissions", [])
    if permission.startswith("allow-")
}
missing_capability = sorted(lib_registered - capability_commands)
stale_capability = sorted(capability_commands - lib_registered)
if missing_capability:
    problems.append("capabilities/default.json is missing allow permissions: " + ", ".join(missing_capability))
if stale_capability:
    problems.append("capabilities/default.json has stale allow permissions: " + ", ".join(stale_capability))

lib_text = lib_path.read_text()
if "tauri::mobile_entry_point" not in lib_text or not re.search(r"pub\s+fn\s+run\s*\(", lib_text):
    problems.append("Android mobile entry point run() is missing")
if problems:
    for problem in problems:
        print("::error::" + problem, file=sys.stderr)
    sys.exit(1)
print(
    f"Entry-point IPC OK: {len(main_commands)} upstream commands, "
    f"{len(lib_commands)} library commands, {len(lib_registered)} registered/permitted"
)
PY

# Include the reconciliation in the same merge commit when possible. If upstream was already
# merged (for example by native Sync fork), make a separate, reviewable reconciliation commit.
if ! git diff --quiet -- "$LIB_PATH" "$BASE_PATH"; then
  git add -- "$LIB_PATH" "$BASE_PATH"
  if [[ "$amend_merge" == true ]]; then
    git commit --amend --no-edit
  else
    git commit -m "Reconcile Android entry point with upstream ${upstream_sha:0:12}"
  fi
fi
merge_sha=$(git rev-parse HEAD)

if [[ "$VALIDATE" == true ]]; then
  scripts/check-versions.sh
  git diff --check "${target_sha}..HEAD"
  if [[ -f app/package.json ]]; then
    (cd app && npm ci --no-audit --no-fund && npm run build)
  fi
  if [[ "$VALIDATE_CARGO" == true ]]; then
    command -v cargo >/dev/null 2>&1 || fail "VALIDATE_CARGO=true requires cargo."
    cargo fmt --all -- --check
    cargo check -p ps5-dump-forge-gui --all-targets --locked
  fi
  if [[ "$VALIDATE_ANDROID" == true ]]; then
    [[ -n "${ANDROID_HOME:-}" ]] || fail "VALIDATE_ANDROID=true requires ANDROID_HOME and the Android SDK/NDK."
    [[ -n "${ANDROID_NDK_HOME:-}" ]] || fail "VALIDATE_ANDROID=true requires ANDROID_NDK_HOME."
    echo "=== Validating the customized Android ARM64 APK before any push ==="
    scripts/release-android.sh
  fi
fi

[[ -z "$(git status --porcelain --untracked-files=no)" ]] \
  || fail "Validation changed tracked files; refusing to push an unreviewed result."

# Do not overwrite a teammate's newer push. A normal push is the final race check as well.
cd "$ROOT"
git fetch --no-tags origin "+refs/heads/${TARGET_REF}:refs/remotes/origin/${TARGET_REF}"
latest_target=$(git rev-parse --verify "refs/remotes/origin/${TARGET_REF}")
[[ "$latest_target" == "$target_sha" ]] \
  || fail "$TARGET_REF moved during validation; no push was attempted. Run sync again."

pushed=false
if [[ "$PUSH" == true && "$merge_sha" != "$target_sha" ]]; then
  git -C "$worktree" push origin "HEAD:refs/heads/${TARGET_REF}"
  pushed=true
fi

emit merge_sha "$merge_sha"
emit pushed "$pushed"
printf 'Sync validated: target=%s upstream=%s base=%s merge=%s pushed=%s\n' \
  "$target_sha" "$upstream_sha" "$base_sha" "$merge_sha" "$pushed"
