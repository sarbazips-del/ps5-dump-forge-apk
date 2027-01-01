#!/usr/bin/env python3
"""The fork's Tauri entry point: upstream's shell lives in `lib.rs` (Android enters `run()`),
`main.rs` is a shim that calls it, and the IPC surface is one list repeated four times (the
commands, `generate_handler!`, `build.rs`'s COMMANDS and `capabilities/default.json`).

`scripts/sync-upstream.sh` runs this after every upstream merge so a sync cannot push a tree that
lost an upstream command, an Android-only command, or a permission (AGENTS.md, fork rules).
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIB = ROOT / "app/src-tauri/src/lib.rs"
MAIN = ROOT / "app/src-tauri/src/main.rs"
BUILD = ROOT / "app/src-tauri/build.rs"
CAPS = ROOT / "app/src-tauri/capabilities/default.json"

# Android's own commands: the APK cannot lose them.
ANDROID_COMMANDS = {
    "android_storage_info",
    "android_pick_folder",
    "android_pick_file",
    "android_forget_saf_uri",
    "android_open_app_settings",
    "android_request_notifications",
    "android_request_all_files",
    "diag_read_logs",
    "diag_write_event",
    "diag_clear_logs",
    "diag_share_logs",
}

FN = re.compile(r"\b(?:pub\s+)?(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)")


def strip_comments(text: str) -> str:
    return re.sub(r"/\*.*?\*/|//[^\n]*", "", text, flags=re.S)


def commands(text: str) -> set[str]:
    lines = text.splitlines()
    found: set[str] = set()
    for index, line in enumerate(lines):
        if not line.strip().startswith("#[tauri::command"):
            continue
        # Attributes such as #[allow(...)] may sit between the command attribute and the fn.
        for candidate in lines[index + 1 : index + 12]:
            if candidate.strip().startswith("#[tauri::command"):
                break
            match = FN.search(candidate)
            if match:
                found.add(match.group(1))
                break
    return found


def registered(text: str) -> set[str]:
    match = re.search(
        r"\.invoke_handler\(\s*tauri::generate_handler!\[(.*?)\]\s*\)", text, re.S
    )
    if not match:
        return set()
    body = re.sub(r"#\[[^\]]*\]", "", match.group(1))
    body = strip_comments(body)
    return {
        name.split("::")[-1]
        for name in re.findall(r"(?:[A-Za-z_]\w*::)*([A-Za-z_]\w*)", body)
    }


def main() -> int:
    lib = LIB.read_text()
    shim = MAIN.read_text()
    build = BUILD.read_text()
    capability = json.loads(CAPS.read_text())

    problems: list[str] = []

    cmds = commands(lib)
    reg = registered(lib)
    missing = sorted(cmds - reg)
    if missing:
        problems.append("commands missing from invoke_handler: " + ", ".join(missing))

    # A reconciliation that ran on a stale base can leave a command declared (or registered) twice.
    declared: list[str] = []
    for line in strip_comments(lib).splitlines():
        match = re.match(r"\s*(?:pub\s+)?(?:async\s+)?fn\s+([A-Za-z_][A-Za-z0-9_]*)", line)
        if match and match.group(1) in cmds:
            declared.append(match.group(1))
    doubled = sorted({name for name in declared if declared.count(name) > 1})
    if doubled:
        problems.append("commands declared twice in lib.rs: " + ", ".join(doubled))
    handler = re.search(
        r"\.invoke_handler\(\s*tauri::generate_handler!\[(.*?)\]\s*\)", lib, re.S
    )
    if handler:
        names = [
            name.split("::")[-1]
            for name in re.findall(
                r"(?:[A-Za-z_]\w*::)*([A-Za-z_]\w*)",
                strip_comments(re.sub(r"#\[[^\]]*\]", "", handler.group(1))),
            )
        ]
        repeated = sorted({name for name in names if names.count(name) > 1})
        if repeated:
            problems.append(
                "commands registered twice in invoke_handler: " + ", ".join(repeated)
            )

    lost = sorted(ANDROID_COMMANDS - cmds)
    if lost:
        problems.append("Android commands lost from lib.rs: " + ", ".join(lost))

    match = re.search(r"const COMMANDS:\s*&\[&str\]\s*=\s*&\[(.*?)\];", build, re.S)
    if not match:
        problems.append("app/src-tauri/build.rs has no COMMANDS manifest")
    else:
        listed = set(
            re.findall(r'"([A-Za-z_]\w*)"', strip_comments(match.group(1)))
        )
        if listed - reg:
            problems.append(
                "build.rs COMMANDS has entries not registered: "
                + ", ".join(sorted(listed - reg))
            )
        if reg - listed:
            problems.append(
                "build.rs COMMANDS misses registrations: "
                + ", ".join(sorted(reg - listed))
            )

    granted = {
        permission[len("allow-") :].replace("-", "_")
        for permission in capability.get("permissions", [])
        if permission.startswith("allow-")
    }
    if reg - granted:
        problems.append(
            "capabilities/default.json misses permissions: "
            + ", ".join(sorted(reg - granted))
        )
    if granted - reg:
        problems.append(
            "capabilities/default.json grants unregistered commands: "
            + ", ".join(sorted(granted - reg))
        )

    if "tauri::mobile_entry_point" not in lib or not re.search(
        r"pub\s+fn\s+run\s*\(", lib
    ):
        problems.append("lib.rs has lost the mobile entry point `run()`")

    if (
        "ps5_dump_forge_gui_lib::run()" not in shim
        or len(shim.splitlines()) > 20
    ):
        problems.append(
            "main.rs is no longer the desktop shim over ps5_dump_forge_gui_lib::run()"
        )

    if problems:
        for problem in problems:
            print("::error::" + problem, file=sys.stderr)
        return 1

    print(
        f"entry point OK: {len(cmds)} commands, {len(reg)} registered, "
        f"{len(granted)} permitted"
    )
    return 0


def repair() -> int:
    """Bring build.rs's COMMANDS and capabilities/default.json in line with lib.rs's
    registrations. Keeps the fork's Android entries: they are registrations too."""
    lib = LIB.read_text()
    reg = registered(lib)
    build = BUILD.read_text()
    match = re.search(r"const COMMANDS:\s*&\[&str\]\s*=\s*&\[(.*?)\];", build, re.S)
    if not match:
        print("::error::app/src-tauri/build.rs has no COMMANDS manifest", file=sys.stderr)
        return 1
    listed = re.findall(r'"([A-Za-z_]\w*)"', match.group(1))
    kept = [name for name in listed if name in reg]
    added = [name for name in sorted(reg) if name not in listed]
    if added:
        print("build.rs COMMANDS += " + ", ".join(added))
    order = {name: index for index, name in enumerate(listed)}
    final = sorted(kept, key=lambda name: order.get(name, len(listed) + sorted(reg).index(name)))
    if added:
        final = kept + added
    indent = "    "
    body = "".join(f'{indent}"{name}",\n' for name in final)
    new = build[: match.start(1)] + "\n" + body + build[match.end(1) :]
    if new != build:
        BUILD.write_text(new)

    capability = json.loads(CAPS.read_text())
    permissions = capability.get("permissions", [])
    granted = {
        permission[len("allow-") :].replace("-", "_")
        for permission in permissions
        if permission.startswith("allow-")
    }
    core = [p for p in permissions if not p.startswith("allow-")]
    wanted = sorted(reg)
    renamed = {name: "allow-" + name.replace("_", "-") for name in wanted}
    keep = [p for p in permissions if p.startswith("allow-") and p in renamed.values()]
    order = {p: index for index, p in enumerate(permissions)}
    keep.sort(key=lambda p: order[p])
    missing = [renamed[name] for name in wanted if renamed[name] not in keep]
    if missing:
        print("capabilities permissions += " + ", ".join(missing))
    result = core + keep + missing
    if result != permissions:
        capability["permissions"] = result
        CAPS.write_text(json.dumps(capability, indent=2) + "\n")
    stale = sorted(granted - reg)
    if stale:
        print("capabilities permissions removed: " + ", ".join(stale))
    return 0


if __name__ == "__main__":
    if "--repair" in sys.argv[1:]:
        status = repair()
        if status:
            sys.exit(status)
    sys.exit(main())
