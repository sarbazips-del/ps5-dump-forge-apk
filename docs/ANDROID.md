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

The Android-only dependency `tauri-plugin-android-fs = 31.0.1` is registered only for Android. It uses Android's Storage Access Framework (SAF) for native file and directory selection and for writing results through the system save dialog. The app does not request broad `MANAGE_EXTERNAL_STORAGE` / all-files access.

### Implemented in this branch

- Build's source picker offers **Select file** or **Select folder** and opens the native Android document picker.
- A selected file is streamed into the app's private `app_cache_dir/forge-imports` as a regular seekable file. A selected game folder is recursively staged there, retaining its relative folder structure.
- Copies use `std::io::copy` on a blocking worker; the whole source is never loaded into a `Vec<u8>`. File length is checked when the provider supplies it. Partial imports are removed when a file copy fails.
- Before a new import, inactive staging entries are pruned. An entry used by a currently running job is left alone.
- Android's local root in the app file browser is limited to the app's private data directory; it does not enumerate `/`, `/proc` or Linux mount points.
- Completed single-file outputs (PKG and PS5 image formats) offer **Export to Android storage**, which opens the system Save dialog. Completed folder outputs (including folder conversions, extracts, transfers and DLC output folders) offer a directory destination picker and are copied recursively.
- Export uses bounded streaming. Symbolic links and special filesystem nodes are not followed. The folder exporter caps traversal at 250,000 entries. Single-file export removes the incomplete provider file when the copied length does not match.

### Important limitations

The current conversion engine and its commands still accept normal filesystem paths, not `content://` URIs. Therefore the source selected through SAF is **staged as a second copy** in the app's private cache before inspection or conversion. The free internal storage needed can be close to the full input size, in addition to the eventual output size. Streaming bounds RAM use; it does not eliminate this extra disk-space requirement. Cloud/document providers can also take time to download a remote file before exposing its stream.

The selected SAF permission is used while staging; the app does not yet retain a persisted source URI as a long-term bookmark. If Android clears the app cache or the staging file is removed, select the source again. The custom Files explorer, delete/move operations, and default output-directory picker are still path-based and currently see only the app-private root on Android; they are not yet a full SAF browser for Downloads, SD cards and USB volumes. Export is the supported route to place completed results in a user-selected public location.

A folder export can leave partial files in the chosen destination if the provider refuses a later write or the operation is interrupted; inspect/remove that partial folder before retrying. A cloud or removable-storage provider may be slower than local storage. Real-device tests are still required for USB OTG, SD cards, very large files, revoked permissions and activity/process recreation.


## Signing and updates

For repeatable upgrades, configure all four repository Actions secrets:

- `ANDROID_KEYSTORE_BASE64`
- `ANDROID_KEYSTORE_PASSWORD`
- `ANDROID_KEY_ALIAS`

Without a persistent keystore, CI creates a temporary signing key so that a Release APK can still be tested. A build signed by a new temporary key cannot be assumed to update an APK signed by an earlier key. Never commit keystore files or passwords.

The Android version is derived from the same Cargo / Tauri / npm project version and is checked by `scripts/check-versions.sh`. A release build should use the matching `vX.Y.Z` release tag.
