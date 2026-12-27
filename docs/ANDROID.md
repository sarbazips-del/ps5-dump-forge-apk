# Android ARM64 port and release build

This document describes the Android build foundation for the existing Tauri 2 + React + Rust application. It does **not** describe a separate Android reimplementation: the Android package is intended to reuse the existing Rust workspace, commands, conversion engine, Workbench and Connect code.

## Supported release target

| Item | Value |
|---|---|
| CPU ABI | `arm64-v8a` only |
| Rust target | `aarch64-linux-android` |
| Android minimum | API 34 (Android 14) |
| Android compile / target | API 37 (Android 17 Preview SDK) |
| Android NDK | 28.2.13676358 |
| Android Build-Tools | 37.0.0 |
| Java | Temurin 17 |
| Rust | Repository-pinned toolchain (currently 1.100.0) |
| Tauri / Tauri CLI | 2.12.x, kept together by the app lockfile |
| Output | Optimized, signed Release APK; never a debug APK |
| Page size | 16 KB ELF alignment verified in CI |

API 37 is currently acquired from the Android SDK Preview channel. The app's `minSdkVersion` remains 34, so the preview SDK is used to compile and target the app, not to require an Android 17 device to install it. Android 14+ devices remain the minimum supported devices.

## Reproducible CI build

The authoritative build is `.github/workflows/android-arm64.yml`. It performs these steps:

1. Installs the pinned JDK, Android SDK platform / Build-Tools, and NDK.
2. Installs the Rust target `aarch64-linux-android`.
3. Restores Cargo, Gradle and npm caches.
4. Prepares the Android NDK compiler and Bionic compatibility settings.
5. Checks version consistency and the shared Rust library crate types.
6. Installs the frontend dependencies and generates Tauri's native Android Gradle project.
7. Configures one ABI and the Release signing configuration.
8. Builds with Tauri's Android Release command.
9. Verifies package ID, app version, debuggable=false, ABI set, APK signature, API levels and 16 KB ZIP alignment.
10. Uploads the APK as a GitHub Actions artifact and, when explicitly requested or building a release tag, attaches it to the existing GitHub Release.

For a local Linux build runner with the same toolchain installed:

```bash
rustup target add aarch64-linux-android
cd app
npm ci
npm run tauri android init -- --ci --skip-targets-install
cd ../
export ANDROID_HOME="$HOME/Android/Sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export NDK_HOME="$ANDROID_SDK_ROOT/ndk/28.2.13676358"
export RUNNER_TEMP="${RUNNER_TEMP:-/tmp}"
export GITHUB_ENV="${GITHUB_ENV:-/tmp/forge-android-env}"
touch "$GITHUB_ENV"
bash scripts/android/prepare-android-toolchain.sh
set -a
source "$GITHUB_ENV"
set +a
cd app
npm run tauri android build -- --apk --target aarch64 --ci
```

The generated APK is under `app/src-tauri/gen/android/app/build/outputs/apk/`.

## Native linker compatibility

The core workspace uses `unrar_sys 0.5.8`, which compiles vendored C++ UnRAR sources. Its build script unconditionally asks the linker for `pthread`; Android Bionic supplies pthread APIs from libc and does not ship a separate `libpthread.so`. The same vendored code calls `lutimes`, so the Android C/C++ sysroot must use an API level that provides its declaration.

`scripts/android/prepare-android-toolchain.sh` therefore:

- selects the NDK's API-34 AArch64 Clang and Clang++;
- creates an empty `libpthread.a` compatibility archive (pthread symbols still resolve from Bionic libc);
- links the static C++ runtime required by the vendored UnRAR objects;
- sets the Rust target linker; and
- enables 16 KB maximum ELF page alignment.

This is scoped to the Android ARM64 target. It does not change Windows, macOS, Linux desktop or PS5 builds.

## Android storage and SAF

The Android-only dependency `tauri-plugin-android-fs = 31.0.1` is registered only for Android. It provides the native Storage Access Framework (SAF) primitives: file and directory pickers, persisted URI grants, file metadata, read/write file descriptors and directory operations. The plugin's default configuration does not request broad all-files storage permission.

**Important integration boundary:** plugin registration is the native prerequisite, not proof that every desktop `PathBuf` operation has been converted to SAF. The current engine and desktop file browser operate on filesystem paths. Android integration must keep the SAF URI and its granted descriptor alive for the full operation, reject providers that expose a non-seekable pipe for random-access game images, and use bounded streaming when staging or exporting. Do not convert a `content://` URI into a fake filesystem path and do not read a large game image into a `Vec<u8>`.

The following are explicit acceptance requirements before calling the Android port feature-complete:

- Select PKG / EXFAT / FFPKG / FFPFS / FFPFSC / archive files through SAF, including USB OTG and SD-card providers.
- Persist and restore URI permissions; handle revoked permissions without crashing.
- Preserve seekable random-access reads for PS5 game images. Providers returning pipes or sockets must be rejected with a clear, actionable message unless a streaming adapter is implemented for that operation.
- Write outputs through a user-selected SAF destination, with safe create-new / overwrite confirmation and cleanup of partial outputs.
- Keep conversion, inspect, verify, archive, ZSTD / LZ4 and Workbench operations off the UI thread, bounded in RAM, cancellable, and recoverable after activity recreation.
- Verify real 50–150 GB input files on physical ARM64 hardware and measure read/write throughput and free-space requirements.
- Exercise Connect / FLINK / NAS and PS5 payload transfers on a real network.

## Signing and updates

For repeatable upgrades, configure all four repository Actions secrets:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`

Without a persistent keystore, CI creates a temporary signing key so that a Release APK can still be tested. A build signed by a new temporary key cannot be assumed to update an APK signed by an earlier key. Never commit keystore files or passwords.

The Android version is derived from the same Cargo / Tauri / npm project version and is checked by `scripts/check-versions.sh`. A release build should use the matching `vX.Y.Z` release tag.
