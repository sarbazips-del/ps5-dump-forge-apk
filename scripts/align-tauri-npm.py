#!/usr/bin/env python3
"""Keep the npm Tauri packages on the Rust `tauri` minor.

The Android build hard-fails when `@tauri-apps/api` or `@tauri-apps/cli` is ahead of the Rust
`tauri` crate (the CLI generates the Android project against its own API). `scripts/sync-upstream.sh`
runs this after merging upstream so a bump on one side cannot leave the APK unbuildable.

  scripts/align-tauri-npm.py           align when the minors differ (needs the npm registry)
  scripts/align-tauri-npm.py --check   only report a mismatch (never needs the network)
"""

import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CARGO_LOCK = ROOT / "Cargo.lock"
PACKAGE = ROOT / "app/package.json"
PACKAGE_LOCK = ROOT / "app/package-lock.json"
PACKAGES = ("@tauri-apps/api", "@tauri-apps/cli")


def rust_tauri_version() -> tuple[int, int, int]:
    text = CARGO_LOCK.read_text()
    for block in re.split(r"(?m)^(?=\[\[package\]\]$)", text):
        if re.search(r'^name = "tauri"$', block, re.M):
            version = re.search(r'^version = "([^"]+)"', block, re.M)
            if version:
                parts = version.group(1).split(".")
                return int(parts[0]), int(parts[1]), int(parts[2]) if len(parts) > 2 else 0
    raise SystemExit("Cargo.lock has no `tauri` package")


def npm_versions() -> dict[str, str]:
    lock = json.loads(PACKAGE_LOCK.read_text())
    packages = lock.get("packages", {})
    found = {}
    for name in PACKAGES:
        entry = packages.get(f"node_modules/{name}")
        if entry and "version" in entry:
            found[name] = entry["version"]
    return found


def major_minor(version: str) -> tuple[int, int]:
    parts = version.split(".")
    return int(parts[0]), int(parts[1])


def main() -> int:
    check_only = "--check" in sys.argv[1:]
    rust = rust_tauri_version()
    rust_minor = (rust[0], rust[1])
    npm = npm_versions()
    if len(npm) != len(PACKAGES):
        missing = [name for name in PACKAGES if name not in npm]
        print(
            "::error::app/package-lock.json has no installed version for: " + ", ".join(missing),
            file=sys.stderr,
        )
        return 1

    off = {name: version for name, version in npm.items() if major_minor(version) != rust_minor}
    if not off:
        print(f"tauri npm packages match the Rust tauri {rust[0]}.{rust[1]} minor")
        return 0

    detail = ", ".join(f"{name} {version}" for name, version in off.items())
    if check_only:
        print(
            f"::error::@tauri-apps packages ({detail}) are not on the Rust tauri "
            f"{rust[0]}.{rust[1]} minor; run scripts/align-tauri-npm.py",
            file=sys.stderr,
        )
        return 1

    # A declared range already on the Rust minor is kept as written; only one that points at
    # another minor is repinned, so a lockfile-only drift does not rewrite package.json.
    text = PACKAGE.read_text()
    for name, resolved in off.items():
        declared = re.search(rf'"{re.escape(name)}":\s*"([^"]*)"', text)
        if not declared:
            raise SystemExit(f"app/package.json has no {name} dependency to align")
        digits = re.search(r"(\d+)\.(\d+)", declared.group(1))
        if not digits or (int(digits.group(1)), int(digits.group(2))) != rust_minor:
            wanted = f"~{rust_minor[0]}.{rust_minor[1]}.0"
            text, count = re.subn(
                rf'("{re.escape(name)}":\s*")[^"]*(")',
                rf"\g<1>{wanted}\g<2>",
                text,
            )
            if count != 1:
                raise SystemExit(f"app/package.json has no {name} dependency to align")
            print(f"Pinned {name} to {wanted} (Rust tauri {rust[0]}.{rust[1]})")
    PACKAGE.write_text(text)

    # Refresh only the lockfile: no node_modules needed, and nothing else in it is upgraded.
    subprocess.run(
        ["npm", "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund"],
        cwd=ROOT / "app",
        check=True,
    )

    npm = npm_versions()
    still = {name: version for name, version in npm.items() if major_minor(version) != rust_minor}
    if still:
        detail = ", ".join(f"{name} {version}" for name, version in still.items())
        print(
            f"::error::npm install left @tauri-apps off the Rust tauri minor: {detail}",
            file=sys.stderr,
        )
        return 1
    print(f"tauri npm packages now match the Rust tauri {rust[0]}.{rust[1]} minor")
    return 0


if __name__ == "__main__":
    sys.exit(main())
