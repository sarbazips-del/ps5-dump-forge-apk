#!/usr/bin/env bash
# Prepare the Android ARM64 C/C++ toolchain environment.
# The Cargo build script app/src-tauri/build.rs creates the Bionic pthread
# compatibility archive and emits the Rust link directives in the correct crate.
set -euo pipefail

: "${NDK_HOME:?NDK_HOME must point to the installed Android NDK}"
: "${GITHUB_ENV:?GITHUB_ENV is required}"

toolchain="$NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"
clang="$toolchain/aarch64-linux-android34-clang"
clangxx="$toolchain/aarch64-linux-android34-clang++"
llvm_ar="$toolchain/llvm-ar"

for tool in "$clang" "$clangxx" "$llvm_ar"; do
  [[ -x "$tool" ]] || { echo "::error::Missing Android NDK tool: $tool"; exit 1; }
done

{
  printf 'CC_aarch64-linux-android=%s\n' "$clang"
  printf 'CXX_aarch64-linux-android=%s\n' "$clangxx"
  printf 'AR_aarch64-linux-android=%s\n' "$llvm_ar"
  printf 'CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=%s\n' "$clang"
  printf 'ANDROID_PLATFORM=android-34\n'
} >> "$GITHUB_ENV"

echo "Android C compiler: $clang"
echo "Android C++ compiler: $clangxx"
echo "Android target API: 34 (minSdk 34)"
echo "Rust ARM64 linker: $clang"
echo "Bionic pthread and C++ link compatibility is emitted by app/src-tauri/build.rs"
