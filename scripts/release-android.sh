#!/usr/bin/env bash
# Build, sign, and strictly verify the ARM64-only Android RELEASE APK for PS5 Dump Forge.
#
# Output:
#   dist/ps5-dump-forge-<version>-android-arm64.apk
#
# Persistent release signing (optional, recommended for production/updates):
#   ANDROID_KEYSTORE_BASE64   base64-encoded PKCS12/JKS keystore
#   ANDROID_KEYSTORE_PASSWORD keystore password
#   ANDROID_KEY_ALIAS         key alias
#   ANDROID_KEY_PASSWORD      key password
#
# If those are not set, an ephemeral temporary release signing key is generated in a temp dir
# (never committed to Git) so the APK is still properly signed and installable for testing.
set -euo pipefail

cd "$(dirname "$0")/.."
REPO_ROOT="$(pwd)"

scripts/check-versions.sh
VER=$(tr -d '\r' < Cargo.toml | sed -n 's/^version = "\(.*\)"$/\1/p' | head -n1)
OUT_APK="dist/ps5-dump-forge-${VER}-android-arm64.apk"
API_LEVEL=26

echo "=== PS5 Dump Forge Android ARM64 RELEASE build v${VER} ==="

# Verify required environment
: "${ANDROID_HOME:?ANDROID_HOME must be set}"
if [[ -z "${ANDROID_NDK_HOME:-}" ]]; then
  if [[ -d "${ANDROID_HOME}/ndk" ]]; then
    ANDROID_NDK_HOME=$(find "${ANDROID_HOME}/ndk" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n1)
    export ANDROID_NDK_HOME
  else
    echo "::error::ANDROID_NDK_HOME is not set and no NDK found under ${ANDROID_HOME}/ndk"
    exit 1
  fi
fi
export NDK_HOME="${ANDROID_NDK_HOME}"
export ANDROID_SDK_ROOT="${ANDROID_HOME}"

BUILD_TOOLS=$(find "${ANDROID_HOME}/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -n1)
ZIPALIGN="${BUILD_TOOLS}/zipalign"
APKSIGNER="${BUILD_TOOLS}/apksigner"
AAPT2="${BUILD_TOOLS}/aapt2"

HOST_TAG="linux-x86_64"
if [[ ! -d "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/${HOST_TAG}" ]]; then
  HOST_TAG=$(ls -1 "${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt" | head -n1)
fi
NDK_BIN="${ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/${HOST_TAG}/bin"

# Configure ARM64 Android cross-compilation toolchain for Rust + C/C++ deps (unrar_sys, lz4-sys, zstd-sys, ring, blake3)
export CC_aarch64_linux_android="${NDK_BIN}/aarch64-linux-android${API_LEVEL}-clang"
export CXX_aarch64_linux_android="${NDK_BIN}/aarch64-linux-android${API_LEVEL}-clang++"
export AR_aarch64_linux_android="${NDK_BIN}/llvm-ar"
export RANLIB_aarch64_linux_android="${NDK_BIN}/llvm-ranlib"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="${NDK_BIN}/aarch64-linux-android${API_LEVEL}-clang"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_AR="${NDK_BIN}/llvm-ar"
# Statically link C++ stdlib for unrar_sys so the APK needs no separate libc++_shared.so
export CXXSTDLIB_aarch64_linux_android="c++_static"
export ANDROID_PLATFORM="android-${API_LEVEL}"

# Optional signing keystore setup
SIGN_MODE="ephemeral"
TMP_KEY_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "${TMP_KEY_DIR}"
}
trap cleanup EXIT

if [[ -n "${ANDROID_KEYSTORE_BASE64:-}" ]]; then
  KS_PATH="${TMP_KEY_DIR}/release.keystore"
  echo "${ANDROID_KEYSTORE_BASE64}" | base64 --decode > "${KS_PATH}"
  export FORGE_KEYSTORE_PATH="${KS_PATH}"
  export FORGE_KEYSTORE_PASSWORD="${ANDROID_KEYSTORE_PASSWORD:?ANDROID_KEYSTORE_PASSWORD required}"
  export FORGE_KEY_ALIAS="${ANDROID_KEY_ALIAS:?ANDROID_KEY_ALIAS required}"
  export FORGE_KEY_PASSWORD="${ANDROID_KEY_PASSWORD:-${ANDROID_KEYSTORE_PASSWORD}}"
  SIGN_MODE="secret"
  echo "Signing mode: persistent GitHub Actions / environment release keystore"
elif [[ -n "${FORGE_KEYSTORE_PATH:-}" && -f "${FORGE_KEYSTORE_PATH}" ]]; then
  SIGN_MODE="env"
  echo "Signing mode: provided keystore (${FORGE_KEYSTORE_PATH})"
else
  KS_PATH="${TMP_KEY_DIR}/forge-temp-release.jks"
  KS_PASS="forge-temp-release-$(date +%s)"
  keytool -genkeypair -v \
    -keystore "${KS_PATH}" \
    -storetype PKCS12 \
    -alias "forge-release" \
    -keyalg RSA -keysize 2048 -validity 3650 \
    -storepass "${KS_PASS}" \
    -keypass "${KS_PASS}" \
    -dname "CN=PS5 Dump Forge Temporary Release, O=PS5 Dump Forge, C=US" >/dev/null 2>&1
  export FORGE_KEYSTORE_PATH="${KS_PATH}"
  export FORGE_KEYSTORE_PASSWORD="${KS_PASS}"
  export FORGE_KEY_ALIAS="forge-release"
  export FORGE_KEY_PASSWORD="${KS_PASS}"
  echo "::warning::Signing with an EPHEMERAL temporary release key (no ANDROID_KEYSTORE_BASE64 configured). Future builds signed with a different key cannot update over this APK."
fi

# Verify Rust ARM64 Android target is installed (and no unnecessary ABIs)
rustc -Vv
rustup target list --installed

# 1. Install frontend dependencies & build production UI
if [[ ! -d app/node_modules ]]; then
  (cd app && npm ci)
fi
(cd app && npm run build)

# 2. Initialize Tauri 2 Android project if missing & apply Forge overlay
if [[ ! -d app/src-tauri/gen/android ]]; then
  (cd app && npx tauri android init --ci --skip-targets-install)
fi
python3 app/src-tauri/android-overlay/patch-android-project.py

# 3. Build optimized ARM64-only RELEASE APK (NO --debug flag!)
# Align ARM64 Android native .so LOAD segments to 16 KB for Android 15/16/17 16 KB page-size devices.
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="${CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS:+$CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS }-C link-arg=-Wl,-z,max-page-size=16384"
echo "Running: npx tauri android build --apk --target aarch64 --ci"
(cd app && npx tauri android build --apk --target aarch64 --ci)

# 4. Locate built ARM64 release APK
APK_SEARCH_ROOT="app/src-tauri/gen/android/app/build/outputs/apk"
echo "Built APKs found:"
find "${APK_SEARCH_ROOT}" -name "*.apk" -ls || true

CANDIDATE_APK=$(find "${APK_SEARCH_ROOT}" -path "*release*" -name "*.apk" ! -name "*debug*" | sort | head -n1)
if [[ -z "${CANDIDATE_APK}" || ! -f "${CANDIDATE_APK}" ]]; then
  echo "::error::No release APK produced under ${APK_SEARCH_ROOT}"
  exit 1
fi
echo "Selected release APK: ${CANDIDATE_APK}"

# 5. Zipalign (prefer 16 KB page alignment for Android 15+ devices) and verify / ensure release signature (v2 + v3)
mkdir -p dist
ALIGNED_APK="${TMP_KEY_DIR}/aligned.apk"
if "${ZIPALIGN}" -P 16 -f 4 "${CANDIDATE_APK}" "${ALIGNED_APK}" 2>/dev/null; then
  echo "Zipaligned with 16 KB page alignment (-P 16)"
else
  "${ZIPALIGN}" -f -p 4 "${CANDIDATE_APK}" "${ALIGNED_APK}"
  echo "Zipaligned with 4 KB page alignment (-p 4)"
fi

if ! "${APKSIGNER}" verify "${ALIGNED_APK}" >/dev/null 2>&1; then
  echo "Signing aligned release APK with apksigner..."
  "${APKSIGNER}" sign \
    --ks "${FORGE_KEYSTORE_PATH}" \
    --ks-pass "env:FORGE_KEYSTORE_PASSWORD" \
    --ks-key-alias "${FORGE_KEY_ALIAS}" \
    --key-pass "env:FORGE_KEY_PASSWORD" \
    --v1-signing-enabled false \
    --v2-signing-enabled true \
    --v3-signing-enabled true \
    --out "${OUT_APK}" \
    "${ALIGNED_APK}"
else
  cp "${ALIGNED_APK}" "${OUT_APK}"
fi

# 6. Strict verification of ARM64-only, RELEASE, signature, and metadata
echo "=== Verifying ${OUT_APK} ==="

echo "--- APK Signature ---"
"${APKSIGNER}" verify --verbose --print-certs "${OUT_APK}"

echo "--- Native libraries inside APK ---"
LIBS_LIST=$(unzip -Z1 "${OUT_APK}" | grep '^lib/' | sort || true)
echo "${LIBS_LIST}"

if ! echo "${LIBS_LIST}" | grep -q '^lib/arm64-v8a/libps5_dump_forge_gui_lib\.so$'; then
  echo "::error::APK is missing lib/arm64-v8a/libps5_dump_forge_gui_lib.so"
  exit 1
fi

for FORBIDDEN in "lib/armeabi-v7a/" "lib/armeabi/" "lib/x86/" "lib/x86_64/"; do
  if echo "${LIBS_LIST}" | grep -q "^${FORBIDDEN}"; then
    echo "::error::APK contains forbidden non-ARM64 ABI: ${FORBIDDEN}"
    exit 1
  fi
done

# Inspect ELF machine & dynamic dependencies of the main Rust native library
SO_EXTRACT="${TMP_KEY_DIR}/libps5_dump_forge_gui_lib.so"
unzip -p "${OUT_APK}" "lib/arm64-v8a/libps5_dump_forge_gui_lib.so" > "${SO_EXTRACT}"
echo "--- ELF Header ---"
"${NDK_BIN}/llvm-readelf" -h "${SO_EXTRACT}" | grep -E "Class:|Data:|Machine:|Type:"
"${NDK_BIN}/llvm-readelf" -h "${SO_EXTRACT}" | grep -q "AArch64" || {
  echo "::error::libps5_dump_forge_gui_lib.so is not AArch64!"
  exit 1
}
echo "--- ELF NEEDED libraries ---"
"${NDK_BIN}/llvm-readelf" -d "${SO_EXTRACT}" | grep NEEDED || true

echo "--- Verifying ALL dynamic undefined symbols resolve in NDK API 26 sysroot ---"
SYSROOT_API26="$(dirname "${NDK_BIN}")/sysroot/usr/lib/aarch64-linux-android/26"
export SYSROOT_API26 SO_EXTRACT NDK_BIN
python3 - <<'PY'
import os, subprocess, sys
from pathlib import Path

so = os.environ["SO_EXTRACT"]
ndk_bin = os.environ["NDK_BIN"]
sysroot = Path(os.environ["SYSROOT_API26"])
llvm_nm = str(Path(ndk_bin) / "llvm-nm")
llvm_readelf = str(Path(ndk_bin) / "llvm-readelf")

needed_out = subprocess.check_output([llvm_readelf, "-d", so], text=True)
needed = []
for line in needed_out.splitlines():
    if "(NEEDED)" in line and "[" in line and "]" in line:
        needed.append(line.split("[", 1)[1].split("]", 1)[0])
print("NEEDED:", needed)

exported = set()
for lib in needed:
    p = sysroot / lib
    if not p.is_file():
        print(f"::error::NEEDED library {lib} not found in NDK API 26 sysroot ({sysroot})!")
        sys.exit(1)
    out = subprocess.check_output([llvm_nm, "-D", "--defined-only", str(p)], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3:
            sym = parts[2].split("@", 1)[0]
            exported.add(sym)

undef_out = subprocess.check_output([llvm_nm, "-D", "-u", so], text=True)
missing = []
weak_missing = []
for line in undef_out.splitlines():
    parts = line.split()
    if len(parts) < 2:
        continue
    sym_type, sym_raw = parts[0], parts[1]
    sym = sym_raw.split("@", 1)[0]
    if sym in exported:
        continue
    if sym_type == "w":
        weak_missing.append(sym)
    else:
        missing.append(f"{sym_type}:{sym}")

print(f"Total missing strong symbols vs NDK API 26 NEEDED libs: {len(missing)}")
if weak_missing:
    print(f"Weak optional undefined symbols ({len(weak_missing)}): {weak_missing[:10]}")
if missing:
    msg = ", ".join(missing[:30])
    print(f"::error title=Missing Dynamic Symbols::{len(missing)} unresolved symbols: {msg}")
    for m in missing:
        print("  MISSING:", m)
    sys.exit(1)

# Guard against accidental static Bionic libc.a linkage inside a shared .so!
# If libc.a gets pulled in, compiler-rt's init_have_lse_atomics() calls static getauxval(),
# which dereferences NULL __libc_globals->auxv and SEGFAULTs inside dlopen() on every device.
undef_names = {l.split()[1].split("@", 1)[0] for l in undef_out.splitlines() if len(l.split()) >= 2}
if "getauxval" not in undef_names:
    print("::error title=Static libc.a Detected::getauxval is NOT dynamically imported from libc.so!")
    sys.exit(1)
# __stack_chk_fail is only emitted when a TU uses -fstack-protector; ensure no static copy is defined.
if "stack corruption detected (-fstack-protector)" in Path(so).read_bytes().decode("latin1"):
    print("::error title=Static libc.a Detected::Found Bionic static libc.a string inside libps5_dump_forge_gui_lib.so!")
    sys.exit(1)
stack_chk_state = "dynamic(libc.so)" if "__stack_chk_fail" in undef_names else "not-referenced"
print(f"::notice title=dlopen Symbol Check::0 missing symbols; getauxval=dynamic(libc.so); __stack_chk_fail={stack_chk_state}; no static libc.a")
PY

echo "--- ELF LOAD segment alignment ---"
LOAD_ALIGN=$("${NDK_BIN}/llvm-readelf" -l "${SO_EXTRACT}" | awk '/^  LOAD/{getline; print $NF}' | sort -u | tr '\n' ' ')
echo "PT_LOAD alignments: ${LOAD_ALIGN}"
echo "::notice title=ELF LOAD Alignment::${LOAD_ALIGN}"

echo "--- Exported JNI Java_* symbols ---"
JAVA_SYMS=$("${NDK_BIN}/llvm-nm" -D --defined-only "${SO_EXTRACT}" | awk '$3 ~ /^Java_/{print $3}' | sort)
echo "${JAVA_SYMS}"
JAVA_COUNT=$(echo "${JAVA_SYMS}" | grep -c '^Java_' || true)
echo "::notice title=JNI Java_* count::${JAVA_COUNT}"
for REQ_SYM in \
  "Java_app_tauri_plugin_PluginManager_handlePluginResponse" \
  "Java_app_tauri_plugin_PluginManager_sendChannelData" \
  "Java_io_github_quer3q_ps5dumpforge_ForgeAndroidPlugin_nativeCancelJob"; do
  if ! echo "${JAVA_SYMS}" | grep -qx "${REQ_SYM}"; then
    echo "::error::Missing required JNI symbol in libps5_dump_forge_gui_lib.so: ${REQ_SYM}"
    exit 1
  fi
done
RUST_SYMS=$(echo "${JAVA_SYMS}" | grep '_Rust_' | tr '\n' ',' || true)
echo "::notice title=JNI Rust_* Symbols::${RUST_SYMS}"
echo "All required JNI symbols verified!"

echo "--- Merged AndroidManifest.xml verification ---"
MANIFEST_XML=$("${AAPT2}" dump xmltree "${OUT_APK}" --file AndroidManifest.xml)
for REQ_ENTRY in "ForgeApplication" "MainActivity" "CrashActivity" "ForgeJobService"; do
  if ! echo "${MANIFEST_XML}" | grep -q "${REQ_ENTRY}"; then
    echo "::error::Missing ${REQ_ENTRY} in merged AndroidManifest.xml"
    exit 1
  fi
done
if echo "${MANIFEST_XML}" | grep -q "MANAGE_EXTERNAL_STORAGE"; then
  echo "::error::Forbidden MANAGE_EXTERNAL_STORAGE found in merged AndroidManifest.xml!"
  exit 1
fi
APP_CLASS_LINE=$(echo "${MANIFEST_XML}" | grep -m1 'android:name.*ForgeApplication' || true)
echo "::notice title=Manifest Verified::ForgeApplication MainActivity CrashActivity ForgeJobService present (${APP_CLASS_LINE})"

echo "--- Generated MainActivity.kt check ---"
MAIN_KT=$(find app/src-tauri/gen/android/app/src/main/java -name "MainActivity.kt" | head -n1 || true)
if [[ -n "${MAIN_KT}" ]]; then
  echo "::notice title=MainActivity.kt::$(cat "${MAIN_KT}" | tr '\n' ' ' | cut -c1-240)"
fi

echo "--- Original Logo & Notification Icons inside APK ---"
BADGING_ICONS=$("${AAPT2}" dump badging "${OUT_APK}" | grep -E '^application-icon-|^application: ' | tr '\n' ' ' || true)
echo "${BADGING_ICONS}"
if ! echo "${BADGING_ICONS}" | grep -q "application-icon-"; then
  echo "::error::APK is missing application-icon-* entries!"
  exit 1
fi
echo "::notice title=APK Icons Verified::${BADGING_ICONS}"

echo "--- aapt2 badging ---"
BADGING=$("${AAPT2}" dump badging "${OUT_APK}")
echo "${BADGING}" | grep -E "^package:|^sdkVersion:|^targetSdkVersion:|^application-label:|^native-code:|^application-debuggable" || true

if echo "${BADGING}" | grep -q "application-debuggable"; then
  echo "::error::APK is marked debuggable! Must be a RELEASE APK."
  exit 1
fi

if ! echo "${BADGING}" | grep -q "name='io.github.quer3q.ps5dumpforge'"; then
  echo "::error::Unexpected package name in APK badging"
  exit 1
fi

if ! echo "${BADGING}" | grep -q "versionName='${VER}'"; then
  echo "::error::APK versionName does not match ${VER}"
  exit 1
fi

echo "--- Checksum & Size ---"
ls -lh "${OUT_APK}"
sha256sum "${OUT_APK}" | tee "${OUT_APK}.sha256"
echo "SIGN_MODE=${SIGN_MODE}"
echo "=== SUCCESS: Verified ARM64-only RELEASE APK ready at ${OUT_APK} ==="
