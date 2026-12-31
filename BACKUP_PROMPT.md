# PS5 Dump Forge — Full Architecture & Recreation Prompt (Android + Desktop + PS5)

> **Baseline:** `11c3e4f` / Backup `2026-12-31` (Verified working on Android ARM64, Windows, Linux, macOS, and PS5 ELF)
> **Repository:** `sarbazips-del/ps5-dump-forge-apk` (fork of `quer3q/ps5-dump-forge`)

Use this specification to build or restore **PS5 Dump Forge** from scratch to full feature parity, including the Android ARM64 Tauri 2 application, desktop apps, PS5 payload (`.elf`), CLI, and automated GitHub Releases.

---

## 1. Core Architecture & Workspace Layout

Build a **Rust Cargo workspace** (`edition = "2024"`, `resolver = "3"`) paired with a **React 19 + TypeScript + Vite 8 + Tauri 2** frontend:

- **Rust Crates (`crates/`):**
  - `ps5-dump-forge-core`: Core dump inspection, conversion, job queue, `DataDirs`, file deletion/move guards, and transfer primitives.
  - `ps5-dump-forge-exfat`, `ps5-dump-forge-ufs2`, `ps5-dump-forge-pfs`, `ps5-dump-forge-fpkg`, `ps5-dump-forge-patch`, `ps5-dump-forge-archive`, `ps5-dump-forge-lz4`, `ps5-dump-forge-zstd`: Filesystem, FPKG, patch, archive, and compression engines.
  - `ps5-dump-forge-server`, `ps5-dump-forge-flink`, `ps5-dump-forge-smb`, `ps5-dump-forge-ftp`, `ps5-dump-forge-nfs`: Embedded HTTP UI server (port `8095`), Flink/Connect LAN peer transfer, SMB/FTP/NFS clients.
  - `ps5-dump-forge-cli`: Standalone CLI binary.
  - `ps5-dump-forge-ps5`: PS5 payload target (`.elf`) built via `ps5/build.sh` (Docker + `ps5-payload-dev` SDK, PIE with embedded web UI).
  - `ps5-dump-forge-updater`: In-app/CLI self-updater verified against `SHA256SUMS`.
- **Frontend (`app/src/`):**
  - `main.tsx`: Initializes i18n (`initLang()`) before mounting `<ForgeErrorBoundary><App /></ForgeErrorBoundary>`.
  - `App.tsx`, `MobileNav.tsx`, `JobList.tsx`, `Connect.tsx`, `Picker.tsx`, `Settings.tsx`, `AndroidPermissionModal.tsx`, `diag.tsx`: Responsive UI supporting desktop windows and Android mobile navigation (bottom/drawer nav, touch-friendly controls).
  - `locales/*.tsx`: 12-locale i18n (`en`, `fa`, `ar`, `de`, `es`, `fr`, `it`, `ja`, `ko`, `pt`, `ru`, `zh`), each loaded as its own chunk.
  - Dual build modes: `npm run build` (Tauri IPC) and `npm run build:http` (standalone HTTP mode for PS5/NAS).

---

## 2. Tauri 2 & Android ARM64 Implementation

1. **Unified Entry Point (`app/src-tauri/src/lib.rs`):**
   - Use `#[cfg_attr(mobile, tauri::mobile_entry_point)] pub fn run()`.
   - Desktop (`main.rs`) calls `ps5_dump_forge_gui_lib::run()`; Android loads the shared library (`cdylib` / `staticlib` / `rlib`) via JNI.
   - Register all IPC commands in `tauri::generate_handler![...]` including Android-specific commands (`android_storage_info`, `android_pick_folder`, `android_pick_file`, `android_forget_saf_uri`, `android_open_app_settings`, `android_request_notifications`, `android_request_all_files`) and diagnostics (`diag_read_logs`, `diag_write_event`, `diag_clear_logs`, `diag_share_logs`).
   - On Android, initialize `android::init_plugin()` and build the `main` `WebviewWindowBuilder` without desktop-only `.inner_size()` / `.data_directory()`.

2. **Android Overlay (`app/src-tauri/android-overlay/`):**
   - `patch-android-project.py`: Idempotently patches `app/src-tauri/gen/android` after `tauri android init`:
     - Enforces **ARM64-only (`arm64-v8a` / `aarch64-linux-android`)**.
     - Injects `AndroidManifest.xml` permissions: `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`, `CHANGE_WIFI_MULTICAST_STATE`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `WAKE_LOCK`, `POST_NOTIFICATIONS`, `MANAGE_EXTERNAL_STORAGE`, and `usesCleartextTraffic="true"` + `@xml/network_security_config` for LAN/PS5 transfers.
     - Sets `configChanges` on `MainActivity` to preserve state across rotation/resize and registers `.CrashActivity` for native crash reporting.
   - Kotlin classes under `java/io/github/quer3q/ps5dumpforge/`:
     - `ForgeApplication.kt`, `ForgeAndroidPlugin.kt` (SAF folder/file pickers, `MANAGE_EXTERNAL_STORAGE`, notifications, multicast lock), `ForgeJobService.kt` (foreground service for background transfers), `ForgeCrashLogger.kt`, `CrashActivity.kt`.

3. **Version & Naming Consistency:**
   - `Cargo.toml`, `app/src-tauri/tauri.conf.json`, and `app/package.json` must always share the exact same `X.Y.Z` version (verified by `scripts/check-versions.sh`).
   - Android `versionName` = `X.Y.Z`, `versionCode` = `major * 10000 + minor * 100 + patch`.

---

## 3. Build, Signing & Release Automation

1. **Android Build (`scripts/release-android.sh` & `.github/workflows/android.yml`):**
   - Uses pinned Rust toolchain + `aarch64-linux-android`, JDK 17, Android SDK 35, NDK `27.2.12479018`.
   - Builds release APK, signs with `ANDROID_KEYSTORE_*` secrets (or ephemeral keystore if unset), verifies all required JNI symbols and `arm64-v8a` ELF, and outputs `dist/ps5-dump-forge-<ver>-android-arm64.apk`.
2. **Multi-Platform Release (`.github/workflows/release.yml`):**
   - Builds standalone unzipped binaries for Windows (`x86-64`, `arm64` `.exe` + CLI), Linux (`.AppImage` + musl CLI), macOS (`.dmg` + CLI), PS5 (`.elf` via `scripts/release-ps5.sh`), and Android (`arm64` `.apk`).
   - Generates `SHA256SUMS` over all binaries and `payloads.json` via `scripts/make-payloads-json.sh`.
3. **Upstream Sync (`.github/workflows/upstream-sync.yml`):**
   - Tracks `quer3q/ps5-dump-forge/main` by Git SHA ancestry (not tags alone) so post-release commits are detected without breaking Android customizations.
