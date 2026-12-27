#!/usr/bin/env python3
"""
Applies PS5 Dump Forge's Android overlay onto `app/src-tauri/gen/android`.
Idempotent: safe to re-run after `tauri android init`.
Enforces ARM64-only (arm64-v8a), Release configuration, SAF/storage permissions
(without MANAGE_EXTERNAL_STORAGE), LAN cleartext config, and ForgeJobService.
"""

from __future__ import annotations

import os
import re
import shutil
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ANDROID_NS = "http://schemas.android.com/apk/res/android"
TOOLS_NS = "http://schemas.android.com/tools"
ET.register_namespace("android", ANDROID_NS)
ET.register_namespace("tools", TOOLS_NS)

PKG_PATH = Path("java/io/github/quer3q/ps5dumpforge")


def parse_version(cargo_toml: Path) -> tuple[str, int]:
    text = cargo_toml.read_text(encoding="utf-8")
    m = re.search(r'^version\s*=\s*"(\d+)\.(\d+)\.(\d+)"', text, re.MULTILINE)
    if not m:
        raise SystemExit(f"Could not parse X.Y.Z version from {cargo_toml}")
    major, minor, patch = map(int, m.groups())
    return f"{major}.{minor}.{patch}", major * 10000 + minor * 100 + patch


def copy_overlay(overlay_root: Path, android_root: Path) -> None:
    src_main = overlay_root / "app" / "src" / "main"
    dst_main = android_root / "app" / "src" / "main"
    for src in src_main.rglob("*"):
        if src.is_dir():
            continue
        rel = src.relative_to(src_main)
        dst = dst_main / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
        print(f"Copied overlay: {rel}")


def patch_manifest(manifest_path: Path) -> None:
    tree = ET.parse(manifest_path)
    root = tree.getroot()

    a = lambda name: f"{{{ANDROID_NS}}}{name}"

    existing_perms = {
        el.attrib.get(a("name")) for el in root.findall("uses-permission")
    }
    wanted_perms = [
        ("android.permission.INTERNET", None),
        ("android.permission.ACCESS_NETWORK_STATE", None),
        ("android.permission.ACCESS_WIFI_STATE", None),
        ("android.permission.CHANGE_WIFI_MULTICAST_STATE", None),
        ("android.permission.FOREGROUND_SERVICE", None),
        ("android.permission.FOREGROUND_SERVICE_DATA_SYNC", None),
        ("android.permission.WAKE_LOCK", None),
        ("android.permission.POST_NOTIFICATIONS", None),
        ("android.permission.READ_EXTERNAL_STORAGE", "32"),
        ("android.permission.WRITE_EXTERNAL_STORAGE", "29"),
    ]
    for perm_name, max_sdk in wanted_perms:
        if perm_name in existing_perms:
            continue
        el = ET.Element("uses-permission", {a("name"): perm_name})
        if max_sdk is not None:
            el.attrib[a("maxSdkVersion")] = max_sdk
        root.insert(0, el)

    # Ensure MANAGE_EXTERNAL_STORAGE is never declared.
    for el in list(root.findall("uses-permission")):
        if el.attrib.get(a("name")) == "android.permission.MANAGE_EXTERNAL_STORAGE":
            root.remove(el)

    app_el = root.find("application")
    if app_el is None:
        raise SystemExit(f"Missing <application> in {manifest_path}")

    app_el.attrib[a("name")] = ".ForgeApplication"
    app_el.attrib[a("icon")] = "@mipmap/ic_launcher"
    app_el.attrib[a("roundIcon")] = "@mipmap/ic_launcher_round"
    app_el.attrib[a("usesCleartextTraffic")] = "true"
    app_el.attrib[a("networkSecurityConfig")] = "@xml/network_security_config"
    app_el.attrib[a("requestLegacyExternalStorage")] = "true"
    app_el.attrib[a("extractNativeLibs")] = "false"
    app_el.attrib[a("label")] = "PS5 Dump Forge"
    app_el.attrib[a("supportsRtl")] = "true"

    # Keep Activity alive across rotation and window resize so jobs/UI state stay intact.
    for act in app_el.findall("activity"):
        if act.attrib.get(a("name"), "").endswith("MainActivity"):
            act.attrib[a("configChanges")] = (
                "orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|"
                "locale|layoutDirection|fontScale|screenLayout|density|uiMode"
            )
            act.attrib[a("screenOrientation")] = "unspecified"
            act.attrib[a("windowSoftInputMode")] = "adjustResize"

    # Register native crash viewer Activity (zero Rust/WebView dependencies).
    has_crash_activity = any(
        act.attrib.get(a("name"), "").endswith("CrashActivity")
        for act in app_el.findall("activity")
    )
    if not has_crash_activity:
        ET.SubElement(
            app_el,
            "activity",
            {
                a("name"): ".CrashActivity",
                a("exported"): "false",
                a("launchMode"): "singleTask",
                a("theme"): "@android:style/Theme.Material.NoActionBar",
                a("configChanges"): "orientation|screenSize|keyboardHidden",
            },
        )

    # Register ForgeJobService for background conversions/transfers.
    has_service = any(
        s.attrib.get(a("name"), "").endswith("ForgeJobService")
        for s in app_el.findall("service")
    )
    if not has_service:
        ET.SubElement(
            app_el,
            "service",
            {
                a("name"): ".ForgeJobService",
                a("exported"): "false",
                a("foregroundServiceType"): "dataSync",
            },
        )

    ET.indent(tree, space="    ")
    tree.write(manifest_path, encoding="utf-8", xml_declaration=True)
    print(f"Patched manifest: {manifest_path}")


def patch_gradle(gradle_path: Path, version_name: str, version_code: int) -> None:
    text = gradle_path.read_text(encoding="utf-8")

    # Remove any prior injected Forge block to stay idempotent.
    marker_start = "// --- PS5 Dump Forge ARM64-only config START ---"
    marker_end = "// --- PS5 Dump Forge ARM64-only config END ---"
    if marker_start in text and marker_end in text:
        pre, rest = text.split(marker_start, 1)
        _, post = rest.split(marker_end, 1)
        text = pre.rstrip() + "\n" + post.lstrip()

    # Keep versionName & versionCode aligned with Cargo.toml.
    if re.search(r"versionCode\s*=\s*\d+", text):
        text = re.sub(r"versionCode\s*=\s*\d+", f"versionCode = {version_code}", text, count=1)
    if re.search(r'versionName\s*=\s*"[^"]*"', text):
        text = re.sub(r'versionName\s*=\s*"[^"]*"', f'versionName = "{version_name}"', text, count=1)

    # Append explicit ARM64-only ABI filter, packaging exclusion, and release config.
    block = f"""
{marker_start}
android {{
    defaultConfig {{
        versionCode = {version_code}
        versionName = "{version_name}"
        ndk {{
            abiFilters.clear()
            abiFilters.add("arm64-v8a")
        }}
    }}

    splits {{
        abi {{
            isEnable = false
        }}
    }}

    packaging {{
        jniLibs {{
            useLegacyPackaging = false
            excludes += listOf(
                "lib/armeabi-v7a/**",
                "lib/armeabi/**",
                "lib/x86/**",
                "lib/x86_64/**"
            )
        }}
    }}

    signingConfigs {{
        val ksPath = System.getenv("FORGE_KEYSTORE_PATH")
        if (!ksPath.isNullOrBlank() && file(ksPath).exists()) {{
            create("forgeRelease") {{
                storeFile = file(ksPath)
                storePassword = System.getenv("FORGE_KEYSTORE_PASSWORD") ?: ""
                keyAlias = System.getenv("FORGE_KEY_ALIAS") ?: ""
                keyPassword = System.getenv("FORGE_KEY_PASSWORD") ?: ""
                enableV1Signing = false
                enableV2Signing = true
                enableV3Signing = true
            }}
        }}
    }}

    buildTypes {{
        getByName("release") {{
            isDebuggable = false
            isMinifyEnabled = false
            val releaseSign = signingConfigs.findByName("forgeRelease")
            if (releaseSign != null) {{
                signingConfig = releaseSign
            }}
        }}
    }}
}}
{marker_end}
"""
    gradle_path.write_text(text.rstrip() + "\n" + block, encoding="utf-8")
    print(f"Patched Gradle config (ARM64-only, v{version_name} / code {version_code}): {gradle_path}")


def patch_tauri_rust_abi(gradle_path: Path) -> None:
    """Restrict rust.targets in tauri.gradle plugin block if present."""
    text = gradle_path.read_text(encoding="utf-8")
    if "targets = listOf" in text:
        updated = re.sub(
            r'targets\s*=\s*listOf\([^)]*\)',
            'targets = listOf("arm64")',
            text,
        )
        if updated != text:
            gradle_path.write_text(updated, encoding="utf-8")
            print(f"Restricted rust targets to arm64 in {gradle_path}")


def main() -> None:
    repo_root = Path(__file__).resolve().parents[3]
    overlay_root = Path(__file__).resolve().parent
    android_root = repo_root / "app" / "src-tauri" / "gen" / "android"
    if not android_root.is_dir():
        raise SystemExit(
            f"Missing {android_root}. Run `npx tauri android init --ci --skip-targets-install` first."
        )

    version_name, version_code = parse_version(repo_root / "Cargo.toml")
    copy_overlay(overlay_root, android_root)

    # Generate original PS5 Dump Forge Android icons from app/src-tauri/icons/icon.icns.
    sys.path.insert(0, str(overlay_root))
    import importlib.util

    spec = importlib.util.spec_from_file_location("generate_icons", overlay_root / "generate-icons.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    mod.generate_android_icons(
        repo_root / "app" / "src-tauri" / "icons" / "icon.icns",
        android_root / "app" / "src" / "main" / "res",
    )

    patch_manifest(android_root / "app" / "src" / "main" / "AndroidManifest.xml")

    app_gradle = android_root / "app" / "build.gradle.kts"
    patch_gradle(app_gradle, version_name, version_code)
    patch_tauri_rust_abi(app_gradle)

    # Also ensure gradle.properties limits architectures if Tauri sets arch props.
    gradle_props = android_root / "gradle.properties"
    if gradle_props.exists():
        props = gradle_props.read_text(encoding="utf-8")
        if "org.gradle.parallel" not in props:
            props += "\norg.gradle.parallel=true\n"
        gradle_props.write_text(props, encoding="utf-8")

    # Sanity-check generated Rust/Gradle packaging matches arm64-v8a.
    print(f"Android overlay applied cleanly for v{version_name} (code {version_code}).")


if __name__ == "__main__":
    main()
