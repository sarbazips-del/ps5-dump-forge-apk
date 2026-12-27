#!/usr/bin/env bash
# Prepare the Android ARM64 C/C++ and Rust link environment.
#
# Why this exists:
# - the upstream unrar_sys 0.5.8 build script unconditionally links pthread;
#   Android's Bionic exposes pthread APIs through libc and has no libpthread.so.
# - unrar_sys 0.5.8 calls lutimes; its declaration is available from the Android
#   API 26 sysroot. This project intentionally builds against API 34.
# - the UnRAR static C++ objects need the NDK's static libc++ at final link time.
# - NDK r28+ supports 16 KB ELF page alignment; make that explicit for Rust output.
set -euo pipefail

: "${NDK_HOME:?NDK_HOME must point to the installed Android NDK}"
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"
: "${GITHUB_ENV:?GITHUB_ENV is required}"

toolchain="$NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
clang="$toolchain/aarch64-linux-android34-clang"
clangxx="$toolchain/aarch64-linux-android34-clang++"
llvm_ar="$toolchain/llvm-ar"

for tool in "$clang" "$clangxx" "$llvm_ar"; do
  [[ -x "$tool" ]] || { echo "::error::Missing Android NDK tool: $tool"; exit 1; }
done

stubs="$RUNNER_TEMP/forge-android-link-stubs"
mkdir -p "$stubs"
rm -f "$stubs/libpthread.a"
# A valid empty archive satisfies -lpthread. On Android the pthread symbols are
# provided by libc, so no functions are supplied by this compatibility archive.
"$llvm_ar" crs "$stubs/libpthread.a"
"$llvm_ar" t "$stubs/libpthread.a" >/dev/null

{
  printf 'CC_aarch64-linux-android=%s\n' "$clang"
  printf 'CXX_aarch64-linux-android=%s\n' "$clangxx"
  printf 'AR_aarch64-linux-android=%s\n' "$llvm_ar"
  printf 'CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=%s\n' "$clang"
  printf 'CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS=-L native=%s -C link-arg=-lc++_static -C link-arg=-Wl,-z,max-page-size=16384\n' "$stubs"
  printf 'ANDROID_PLATFORM=android-34\n'
} >> "$GITHUB_ENV"

echo "Android C compiler: $clang"
echo "Android C++ compiler: $clangxx"
echo "Android target API: 34 (minSdk 34)"
echo "Rust ARM64 linker: $clang"
echo "Created Bionic pthread compatibility archive: $stubs/libpthread.a"
