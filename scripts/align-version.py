#!/usr/bin/env python3
"""Make every place a build reads the version agree with Cargo.toml's workspace version.

`scripts/sync-upstream.sh` runs this after merging upstream so a version bump upstream reaches
the app, the npm lockfile and both Cargo lockfiles (the Android APK reads tauri.conf.json and
package.json; `scripts/check-versions.sh` refuses a mismatch).

Only the workspace's own crates are touched in Cargo.lock: a naive `version = "x"` rewrite also
hits unrelated crates that happen to share the number (ureq-proto 0.7.4, once).
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

CARGO = ROOT / "Cargo.toml"
TAURI_CONF = ROOT / "app/src-tauri/tauri.conf.json"
PACKAGE = ROOT / "app/package.json"
PACKAGE_LOCK = ROOT / "app/package-lock.json"
LOCKS = [ROOT / "Cargo.lock", ROOT / "fuzz/Cargo.lock"]

# Packages whose version tracks the workspace: everything crates/ and vendor/ build except fuzz.
WORKSPACE_PREFIX = "ps5-dump-forge-"
UNVERSIONED = {"ps5-dump-forge-fuzz", "ps5-dump-forge-fuzz-seedgen"}


def workspace_version() -> str:
    text = CARGO.read_text()
    block = re.search(
        r"^\[workspace\.package\]\s*\n(.*?)(?=^\[|\Z)", text, re.M | re.S
    )
    if not block:
        raise SystemExit("Cargo.toml has no [workspace.package] table")
    match = re.search(r'^version = "([^"]+)"', block.group(1), re.M)
    if not match:
        raise SystemExit("Cargo.toml [workspace.package] has no version")
    return match.group(1)


def set_json_version(path: Path, version: str) -> bool:
    text = path.read_text()
    new, count = re.subn(
        r'(^\s*"version":\s*")[^"]*(")', rf"\g<1>{version}\g<2>", text, count=1, flags=re.M
    )
    if count != 1:
        raise SystemExit(f"{path.relative_to(ROOT)}: no version field to set")
    if new != text:
        path.write_text(new)
        return True
    return False


def set_package_lock_version(path: Path, version: str) -> bool:
    text = path.read_text()
    # The lockfile's own version and the root package entry ("") carry it too.
    new, first = re.subn(
        r'(^\s*"version":\s*")[^"]*(")', rf"\g<1>{version}\g<2>", text, count=1, flags=re.M
    )
    if first != 1:
        raise SystemExit(f"{path.relative_to(ROOT)}: no top-level version to set")
    new, root = re.subn(
        r'("":\s*\{\s*\n\s*"name":\s*"[^"]*",\s*\n\s*"version":\s*")[^"]*(")',
        rf"\g<1>{version}\g<2>",
        new,
        count=1,
    )
    if root != 1:
        raise SystemExit(f'{path.relative_to(ROOT)}: no packages[""] version to set')
    if new != text:
        path.write_text(new)
        return True
    return False


def set_cargo_lock_versions(path: Path, version: str) -> bool:
    text = path.read_text()
    blocks = re.split(r"(?m)^(?=\[\[package\]\]$)", text)
    changed = False
    out = []
    for block in blocks:
        name = re.search(r'^name = "([^"]+)"', block, re.M)
        current = re.search(r'^version = "([^"]+)"', block, re.M)
        if (
            name
            and current
            and name.group(1).startswith(WORKSPACE_PREFIX)
            and name.group(1) not in UNVERSIONED
        ):
            wanted = re.sub(
                r'^version = "[^"]+"',
                f'version = "{version}"',
                block,
                count=1,
                flags=re.M,
            )
            if wanted != block:
                changed = True
            block = wanted
        out.append(block)
    if changed:
        path.write_text("".join(out))
    return changed


def check(version: str) -> bool:
    problems = []
    tauri = json.loads(TAURI_CONF.read_text()).get("version")
    npm = json.loads(PACKAGE.read_text()).get("version")
    if tauri != version:
        problems.append(f"{TAURI_CONF.relative_to(ROOT)} {tauri} != {version}")
    if npm != version:
        problems.append(f"{PACKAGE.relative_to(ROOT)} {npm} != {version}")
    for path in LOCKS:
        text = path.read_text()
        for block in re.split(r"(?m)^(?=\[\[package\]\]$)", text):
            name = re.search(r'^name = "([^"]+)"', block, re.M)
            current = re.search(r'^version = "([^"]+)"', block, re.M)
            if not (name and current):
                continue
            if name.group(1).startswith(WORKSPACE_PREFIX) and name.group(1) not in UNVERSIONED:
                if current.group(1) != version:
                    problems.append(f"{path.relative_to(ROOT)} {name.group(1)} {current.group(1)}")
    lock = json.loads(PACKAGE_LOCK.read_text())
    if lock.get("version") != version:
        problems.append(f"{PACKAGE_LOCK.relative_to(ROOT)} {lock.get('version')}")
    root_pkg = lock.get("packages", {}).get("", {})
    if root_pkg.get("version") != version:
        problems.append(f"{PACKAGE_LOCK.relative_to(ROOT)} packages[''] {root_pkg.get('version')}")
    for problem in problems:
        print(f"::error::{problem}", file=sys.stderr)
    return not problems


def main() -> int:
    version = workspace_version()
    if "--check" in sys.argv[1:]:
        if not check(version):
            return 1
        print(f"versions aligned at {version}")
        return 0
    touched = []
    if set_json_version(TAURI_CONF, version):
        touched.append(str(TAURI_CONF.relative_to(ROOT)))
    if set_json_version(PACKAGE, version):
        touched.append(str(PACKAGE.relative_to(ROOT)))
    if set_package_lock_version(PACKAGE_LOCK, version):
        touched.append(str(PACKAGE_LOCK.relative_to(ROOT)))
    for path in LOCKS:
        if set_cargo_lock_versions(path, version):
            touched.append(str(path.relative_to(ROOT)))
    print(f"version {version}: " + (", ".join(touched) if touched else "already aligned"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
