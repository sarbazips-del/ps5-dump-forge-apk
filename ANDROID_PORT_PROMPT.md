# PS5 Dump Forge — Master Prompt for One-Shot Android ARM64 Port & Maintenance

> Copy and paste the prompt below to any AI coding agent (including smaller/weaker models) when porting a new version of PS5 Dump Forge (or a similar Tauri 2 + Rust + C++ desktop app) to an **Android ARM64-only Release APK**. Following every rule and avoiding every documented trap reproduces the verified working build on the first attempt without hours of trial and error.

---

## Copy-Paste Prompt

You are porting and maintaining **PS5 Dump Forge** (a Tauri 2 + React 19 + TypeScript + Vite + Rust workspace with `unrar_sys` C++ code) as an **Android ARM64-only (`arm64-v8a`) Release APK**.

Follow every instruction below **verbatim and strictly**. Do NOT skip any verification step. Do NOT improvise linker flags, Android permissions, or icon generation differently from what is specified below. Every single trap listed here actually caused real build or runtime crashes on a physical **Xiaomi 2412DPC0AG (Android 17 / API 37, HyperOS 4.0, Dimensity 8400 / `arm64-v8a`)** and is already solved.

---

### 1. Non-Negotiable Requirements

1. **Architecture:** Build **ARM64 only (`arm64-v8a` / `aarch64-linux-android`)**. Never include `armeabi-v7a`, `armeabi`, `x86`, or `x86_64`.
2. **Build Mode:** Always build **Release** (`isDebuggable = false`). Never pass `--debug`.
3. **Signing:** Enable **v2 + v3** signing and **disable v1** (`enableV1Signing = false`, `--v1-signing-enabled false`). Support keystore secrets via `ANDROID_KEYSTORE_BASE64` / `FORGE_KEYSTORE_PATH` with an ephemeral fallback keystore and a clear `::warning::` annotation.
4. **Cross-platform Safety:** Never break Linux, macOS, Windows, PS5, `fuzz`, `fsck`, `cargo fmt --all --check`, `cargo clippy --workspace --all-targets --locked -- -D warnings`, or `cd app && npm run build:http` (the HTTP/PS5 bundle **must NEVER import `@tauri-apps/*`**).
5. **Original App Logo:** Extract the crisp **1024×1024 PNG (`ic10`)** directly from `app/src-tauri/icons/icon.icns` and generate all Android launcher, round, adaptive, and monochrome notification icons from it. Never leave Tauri's default placeholder icon.
6. **All Files Access:** Because this is a sideloaded power-user tool, declare `android.permission.MANAGE_EXTERNAL_STORAGE` (with `tools:ignore="ScopedStorage"`) and present a clean, localized (EN / FA / AR, RTL-aware), graphical onboarding modal (`AndroidPermissionModal.tsx`) that automatically re-checks permission status when the user returns from Android Settings.
7. **Full `.fpkg` Support:** Treat `.fpkg` identically to `.pkg` in both Rust core and frontend UI.
8. **Zero Silent Crashes:** Include the 3-layer persistent crash & diagnostic logging system (Kotlin `ForgeApplication` + `ForgeCrashLogger` + `CrashActivity`, Rust `diag.rs`, Frontend `diag.tsx` + Settings Diagnostics card).
9. **Verify Everything Before Merging:** Never merge into `main` until `Android ARM64 Release` passes every automated binary check (including `dlopen` API-26 symbol resolution, zero static `libc.a`, 16 KB `PT_LOAD` alignment, 25 JNI symbols, merged manifest, icons) AND desktop CI (`fmt`, `clippy`, `ps5`, `fsck`, `fsck-ufs`, tests) is green.

---

### 2. Critical Traps & Exact Fixes (DO NOT REPEAT THESE MISTAKES)

#### Trap 1 — `unrar_sys` fails linking `-lpthread` on Android
- **Symptom:** Linker error `unable to find library -lpthread`.
- **Why:** Android Bionic folds POSIX threads directly into `libc.so`; `unrar_sys/build.rs` unconditionally emits `cargo:rustc-link-lib=pthread`.
- **Exact Fix (`app/src-tauri/build.rs`):** On `CARGO_CFG_TARGET_OS == "android"`, create an empty valid archive `OUT_DIR/android-stubs/libpthread.a` containing bytes `b"!<arch>\n"` and emit `cargo:rustc-link-search=native=<stub_dir>`.

#### Trap 2 — `UnsatisfiedLinkError: cannot locate symbol "_ZTVN10__cxxabiv116__enum_type_infoE"`
- **Symptom:** App installs, launches, and immediately crashes inside `System.loadLibrary("ps5_dump_forge_gui_lib")`.
- **Why:** `unrar_sys` compiles 47 C++ `.cpp` files with `-stdlib=libc++` and `.cpp_link_stdlib(None)`. Without linking `libc++`, RTTI/C++ ABI symbols stay undefined (`U`) inside the `.so`.
- **Exact Fix (`app/src-tauri/build.rs`):** Copy `libc++_static.a` and `libc++abi.a` from the NDK (`<ndk>/toolchains/llvm/prebuilt/<host>/sysroot/usr/lib/<triple>/`) into `OUT_DIR/android-stubs/` and emit:
  ```rust
  println!("cargo:rustc-link-lib=static=c++_static");
  println!("cargo:rustc-link-lib=static=c++abi");
  ```
  (Order matters: `c++_static` **before** `c++abi`.)

#### Trap 3 — **DEADLY** `SIGSEGV` inside `dlopen()` (NULL deref in `getauxval()`)
- **Symptom:** Native crash immediately on launch with only 2 frames inside `base.apk` (e.g. `#00 pc 0x11288cc`, `#01 pc 0x11053b8`), instruction `ldr x8, [x0, #1048]; ldr x9, [x8]` called from `init_have_lse_atomics()` (`AT_HWCAP` / `ro.arch` / `exynos9810`).
- **Why:** If you add the NDK directory `sysroot/usr/lib/aarch64-linux-android` directly to `cargo:rustc-link-search`, **that folder ALSO contains static Bionic `libc.a` (and no `libc.so`)**! `ld.lld` accidentally links `getauxval()` statically from `libc.a`. Inside a shared `.so`, static `__libc_globals->auxv` is NULL, so `dlopen()` always `SIGSEGV`s on every device.
- **Exact Fix:**
  - **NEVER** pass `sysroot/usr/lib/aarch64-linux-android` to `cargo:rustc-link-search`.
  - Copy **ONLY** `libc++_static.a` and `libc++abi.a` into the private `OUT_DIR/android-stubs/` directory (alongside `libpthread.a`).
  - Verify in `scripts/release-android.sh`:
    1. `"stack corruption detected (-fstack-protector)"` must **NOT** appear anywhere in `libps5_dump_forge_gui_lib.so`.
    2. `getauxval` **MUST** be dynamically undefined (`U getauxval`) in `llvm-nm -D -u` (resolved from `libc.so`).
    3. Every strong undefined symbol must exist in NDK API 26 `NEEDED` sysroot libs (`libc.so`, `libm.so`, `libdl.so`, `liblog.so`, `libandroid.so`).
    4. Note: `__stack_chk_fail` may legitimately be unreferenced in release builds — only ban it if defined locally (`stack corruption detected` string).

#### Trap 4 — Android 15 / 16 / 17 16 KB Page-Size Alignment
- **Exact Fix:**
  1. In `scripts/release-android.sh`, export:
     ```bash
     export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="${CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS:+$CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS }-C link-arg=-Wl,-z,max-page-size=16384"
     ```
     (Use the target-specific env var, NOT global `RUSTFLAGS`, so host proc-macro builds are unaffected.)
  2. In `patch-android-project.py`, set `android:extractNativeLibs="false"` on `<application>` AND `packaging { jniLibs { useLegacyPackaging = false } }` in `app/build.gradle.kts`.
  3. Run `"${ZIPALIGN}" -P 16 -f 4` (with fallback to `-f -p 4`).
  4. Verify `llvm-readelf -l` shows `PT_LOAD` alignment `0x4000` (16 KB).

#### Trap 5 — Tauri 2 Kotlin Plugin API Mismatch
- **Exact Fix:** In `ForgeAndroidPlugin.kt` (Tauri 2.12+):
  - Read plugin args with `invoke.getArgs()` (NOT `invoke.args`).
  - Override `override fun load(webView: WebView)` (exact non-null `WebView` signature from `app.tauri.plugin.Plugin`).
  - Keep `ForgeAndroidPlugin` constructor as `class ForgeAndroidPlugin(private val activity: Activity) : Plugin(activity)`.
  - Reuse detached file descriptors per URI in a `ConcurrentHashMap<String, Int>` (`detachedFds`) to prevent FD leaks on re-pick.

#### Trap 6 — Android 15+ Foreground Service Timeout & Permissions
- **Exact Fix (`ForgeJobService.kt`):**
  - Implement `override fun onTimeout(startId: Int, fgsType: Int)` for `dataSync` FGS.
  - Guard `startForegroundService` and `nm.notify(...)` with `try/catch` for `SecurityException` / background-launch restrictions.
  - Use `R.drawable.ic_stat_forge` (monochrome logo silhouette) for notifications.

#### Trap 7 — Opening `.fpkg` & SAF `/proc/self/fd/<fd>` Errors
- **Symptom:** `/proc/self/fd/180 is neither a folder nor a supported image (.exfat, .ffpkg, .ffpfs, .ffpfsc, .pkg) or archive (.zip, .7z, .rar)`.
- **Two Root Causes:**
  1. `.fpkg` was missing from supported image extensions.
  2. Returning bare `/proc/self/fd/<fd>` drops the original filename and extension.
- **Exact Fix:**
  1. Add `"fpkg"` everywhere `"pkg"` is accepted:
     - Rust: `crates/ps5-dump-forge-core/src/{convert.rs,library.rs,patch_build.rs,ps4.rs}`.
     - Frontend: `app/src/{Picker.tsx,common.tsx,JobList.tsx,Files.tsx,Connect.tsx,Install.tsx,build/ps4Update.tsx}`.
     - In `JobList.tsx` `kindOfPath()`, map `fpkg` → `"pkg"`; in `makesPatch()`, use `!/\.f?pkg$/i.test(r.source)`.
  2. In `ForgeAndroidPlugin.kt` `onFilePicked()`:
     - Resolve `DocumentsContract` (`com.android.externalstorage.documents`, `com.android.providers.downloads.documents` for `raw:`, `msf:<id>`, and numeric IDs via `MediaStore.Downloads`, and `com.android.providers.media.documents` via `MediaStore._data`).
     - Fallback to `queryDataColumn(uri)` (`MediaStore.MediaColumns.DATA`) for third-party file managers.
     - If still unresolved, open `ParcelFileDescriptor`, detach/cache FD, and check `Os.readlink("/proc/self/fd/$fd")` — if it points to a real path starting with `/` (not `/proc/`), return that real path (zero bytes copied!).
     - Last resort: create a named symlink `<cacheDir>/saf-links/<safeDisplayName>` → `/proc/self/fd/$fd` (preserving original name and `.fpkg`/`.pkg`/`.exfat` extension with zero bytes copied and full seek support). Never return bare `/proc/self/fd/<fd>` when a display name is available.

#### Trap 8 — `ElementTree` Mangling `xmlns:tools` & AGP Shortening `res/` Names
- **Exact Fix:**
  - In `patch-android-project.py`, call both `ET.register_namespace("android", ANDROID_NS)` and `ET.register_namespace("tools", TOOLS_NS)`.
  - In `scripts/release-android.sh`, check icons using `aapt2 dump badging` (`application-icon-*` / `application: label=... icon='res/...'`) instead of requiring literal `res/mipmap-*` filenames (AGP shortens resource paths in release APKs, e.g. `res/BW.xml`).

#### Trap 9 — Cross-Platform Rust CI (`fmt`, `clippy -D warnings`, Desktop `E0428`)
- Watch out for:
  - Duplicate `fn run` on desktop in `app/src-tauri/src/lib.rs` (rename helper to `fn run_cmd`).
  - Keep `crates/ps5-dump-forge-core/src/finalize.rs` multi-line `#[cfg(any(...))]` matching `rustfmt`.
  - Gate Android-only helpers like `diag::error` with `#[cfg(target_os = "android")]` so `clippy -- -D warnings` never fails with `dead_code` on Linux/Windows/macOS.
  - Use `fs::File::create(&path)` instead of `OpenOptions::new().create(true).write(true).truncate(true)`.
  - Keep lines ≤ 100 chars in all modified Rust files so `cargo fmt --all --check` passes.

#### Trap 10 — Environment & GitHub Actions Quirks
- `app/src-tauri/tauri.android.conf.json` overrides `identifier` to `"io.github.quer3q.ps5dumpforge"` (no hyphens — valid Java package name!) and `minSdkVersion: 26`.
- `app/src-tauri/tauri.conf.json` has `"windows": []`; on Android call `WebviewWindowBuilder::new(app, "main", WebviewUrl::default()).build()` inside `setup()` (with error logging + `show_fatal_crash`).
- Use `actions/cache@v6`, `actions/setup-java@v5`, `actions/upload-artifact@v7`.
- Always verify `cd app && npx tsc --noEmit && npm run build && npm run build:http`.

---

### 3. Complete Architecture & File Map

| Path | Responsibility |
|---|---|
| `app/src-tauri/tauri.android.conf.json` | Overrides `identifier` → `io.github.quer3q.ps5dumpforge`, `minSdkVersion: 26`. |
| `app/src-tauri/build.rs` | Creates `OUT_DIR/android-stubs/{libpthread.a,libc++_static.a,libc++abi.a}` ONLY (no NDK sysroot `-L`!). Links `c++_static` then `c++abi`. Registers all Tauri commands incl. `android_*` and `diag_*`. |
| `app/src-tauri/capabilities/default.json` | Grants `allow-android-*` and `allow-diag-*` permissions. |
| `app/src-tauri/android-overlay/patch-android-project.py` | Idempotently copies overlay, runs `generate-icons.py`, patches `AndroidManifest.xml` (`.ForgeApplication`, `.CrashActivity`, `.ForgeJobService`, `MANAGE_EXTERNAL_STORAGE`, `extractNativeLibs="false"`, icons, cleartext LAN config, `configChanges`), patches `app/build.gradle.kts` (`arm64-v8a` only, `useLegacyPackaging = false`, `enableV1Signing = false`, v2+v3 signing, `isDebuggable = false`). |
| `app/src-tauri/android-overlay/generate-icons.py` | Zero-dependency Python (stdlib `struct` + `zlib` only). Extracts `ic10` 1024×1024 PNG from `app/src-tauri/icons/icon.icns`, samples background (`#171b30`), generates `mipmap-{mdpi..xxxhdpi}/{ic_launcher,ic_launcher_round,ic_launcher_foreground}.png`, `mipmap-anydpi-v26/*.xml`, `values/ic_launcher_background.xml`, and white monochrome `drawable-{mdpi..xxxhdpi}/ic_stat_forge.png`. Deletes conflicting Tauri default launcher vectors. |
| `.../ForgeApplication.kt` | Runs before `MainActivity`, Rust `.so`, and WebView. Initializes `ForgeCrashLogger`, sets `FORGE_LOG_DIR` & `FORGE_EXT_LOG_DIR` via `Os.setenv`, captures Android 11+ `getHistoricalProcessExitReasons`, installs global `UncaughtExceptionHandler` launching `CrashActivity`. |
| `.../ForgeCrashLogger.kt` | Thread-safe rotating logger writing to BOTH internal `<filesDir>/forge-logs/` and external `Android/data/io.github.quer3q.ps5dumpforge/files/forge-logs/` + `logcat` (`PS5DumpForge`). Stores `events.log` (2 MB ring), `crash-latest.log`, `previous-exit.log`. Builds shareable report with device/Android/API/ABI/WebView/RAM/disk info. |
| `.../CrashActivity.kt` | Pure-native crash viewer (zero Rust/WebView deps). Displays selectable monospace report with **Copy**, **Share**, and **Retry** buttons. |
| `.../ForgeAndroidPlugin.kt` | Tauri 2 plugin bridge: SAF folder/file pickers, real-path resolution + `Os.readlink` + named symlink fallback, `detachedFds` reuse, `MANAGE_EXTERNAL_STORAGE` check/request, notification permission, `diagReadLogs`/`diagWriteEvent`/`diagClearLogs`/`diagShareLogs`/`showFatalCrash`, `load()` unread-crash surfacing, `nativeCancelJob` JNI callback. |
| `.../ForgeJobService.kt` | Foreground `dataSync` service with Android 15+ `onTimeout`, `SecurityException` guards, wake lock, cancel action, and `R.drawable.ic_stat_forge`. |
| `app/src-tauri/src/diag.rs` | Installed on line 1 of `run()`. Direct Android `logcat` (`__android_log_write`, tag `PS5DumpForgeRust`), writes to `FORGE_LOG_DIR`/`FORGE_EXT_LOG_DIR`, installs `std::panic::set_hook` with `Backtrace::force_capture()`. |
| `app/src-tauri/src/android.rs` | Safe `register_android_plugin` (logs failure instead of aborting), wraps all plugin commands incl. `request_all_files` and `diag_*`, provides `show_fatal_crash`. |
| `app/src-tauri/src/lib.rs` | Calls `diag::install()` first, logs startup milestones, avoids blind panic on Android `builder.build()` / `window.build()`, exposes `android_*` and `diag_*` commands (cleanly stubbed on desktop). |
| `app/src/android.ts` | Transport-only helpers (no `@tauri-apps` import!) incl. `allFilesGranted` and `androidRequestAllFiles()`. |
| `app/src/AndroidPermissionModal.tsx` | Graphical, glassmorphic dark-theme All Files Access modal using original logo, RTL support, EN/FA/AR copy, auto-recheck on `focus` / `visibilitychange`. |
| `app/src/diag.tsx` | Global `error`, `unhandledrejection`, `console.error` hooks + `ForgeErrorBoundary` fallback UI with Copy / Share / Reload. |
| `app/src/App.tsx`, `app/src/main.tsx`, `app/src/Settings.tsx` | Installs diagnostics before render, wraps `<App />` in `ForgeErrorBoundary`, mounts `<AndroidPermissionModal />`, adds Android **All files access** row and **Diagnostics & crash logs** card in Settings. |
| `crates/ps5-dump-forge-core/src/{convert,library,patch_build,ps4}.rs` & `app/src/{Picker,common,JobList,Files,Connect,Install,build/ps4Update}.tsx` | Complete `.fpkg` support alongside `.pkg`. |
| `scripts/release-android.sh` | Builds frontend + initializes Tauri Android + applies overlay + builds ARM64-only Release APK with 16 KB `PT_LOAD` alignment + `zipalign -P 16 -f 4` + v2/v3 signing + strict automated verification. |
| `.github/workflows/android.yml` | Builds, verifies, emits `::notice::` annotations, and uploads `ps5-dump-forge-android-arm64-release` artifact. |

---

### 4. Mandatory Automated APK Verification Checklist

`scripts/release-android.sh` MUST fail the build unless ALL of the following pass:

1. `apksigner verify --verbose --print-certs`: verifies cleanly, v1 `false`, v2 `true`, v3 `true`.
2. `unzip -Z1`: contains `lib/arm64-v8a/libps5_dump_forge_gui_lib.so` and **zero** `armeabi-v7a`, `armeabi`, `x86`, or `x86_64` libs.
3. `llvm-readelf -h`: `ELF64`, little endian, `DYN`, `AArch64`.
4. `llvm-readelf -l`: `PT_LOAD` alignment is `0x4000` (16 KB).
5. `llvm-readelf -d` + `llvm-nm -D -u` vs NDK API 26 sysroot stubs:
   - **0 missing strong symbols** across all `NEEDED` libs (`libandroid.so`, `libdl.so`, `liblog.so`, `libm.so`, `libc.so`).
   - `getauxval` **IS** dynamically undefined (`U getauxval`).
   - `"stack corruption detected (-fstack-protector)"` is **NOT** in the `.so`.
6. `llvm-nm -D --defined-only`: exports all required `Java_*` symbols (25 total), including:
   - `Java_app_tauri_plugin_PluginManager_handlePluginResponse`
   - `Java_app_tauri_plugin_PluginManager_sendChannelData`
   - `Java_io_github_quer3q_ps5dumpforge_ForgeAndroidPlugin_nativeCancelJob`
   - All 20 `Java_io_github_quer3q_ps5dumpforge_Rust_*` lifecycle symbols.
7. `aapt2 dump xmltree --file AndroidManifest.xml`: contains `ForgeApplication`, `MainActivity`, `CrashActivity`, `ForgeJobService`, `MANAGE_EXTERNAL_STORAGE`.
8. `aapt2 dump badging`:
   - `name='io.github.quer3q.ps5dumpforge'`
   - `versionName` matches `Cargo.toml`
   - `native-code: 'arm64-v8a'`
   - NOT `application-debuggable`
   - `application-icon-*` and `application: label='PS5 Dump Forge'` present.

---

### 5. Debugging Protocol If Any Future Device Crash Occurs

1. Ask the user for the text from **`CrashActivity`** or `Android/data/io.github.quer3q.ps5dumpforge/files/forge-logs/` (or **Settings → Diagnostics & crash logs → Share**).
2. If it is a Java/Kotlin `UnsatisfiedLinkError`, check section 2 Trap 2/3 immediately.
3. If it is a raw native tombstone (`#00 pc 0x... base.apk (offset 0x...)`), run `aarch64-linux-gnu-objdump -d` around each crash PC on the exact APK artifact inside a short-lived GitHub Actions job (since artifact blob redirects may be blocked in restricted sandboxes), inspect referenced strings/symbols, fix the exact cause, remove the temporary workflow, and add a permanent automated check in `scripts/release-android.sh`.
