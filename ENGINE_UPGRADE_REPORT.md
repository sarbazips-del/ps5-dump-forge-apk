# PS5 Dump Forge — Engine Audit & Upgrade Report

**Report date:** 2027-01-01 UTC  
**Upstream:** https://github.com/quer3q/ps5-dump-forge (latest release `v0.7.3`, 2026-12-27)  
**Active fork:** https://github.com/sarbazips-del/ps5-dump-forge-apk  
> Note: `https://github.com/sarbazips-del/ps5-dump-forge` (as written in the mission brief) returns HTTP 404; the real fork is `sarbazips-del/ps5-dump-forge-apk`.  
**Branch of this report:** `arena/abd50104-ps5-dump-forge-apk`  
**Status:** 🟢 **Audit complete; fork synced to upstream `v0.7.4` (`519b13a`); dependency batches 1–3 verified by full Rust CI (`53107775014`, `53137838625`); automatic upstream sync with the ARM64 APK as a hard gate added (§8.3); `ps5upload v14.0.23` rebase still pending** (see §7–§10).

---

## خلاصهٔ اجرایی (فارسی)

ممیزی کامل موتورها، وابستگی‌ها، پچ‌ها و زیرساخت انجام شد. نسخهٔ پروژه (`0.7.4`) با بالادستی (`v0.7.4`) هماهنگ است و آخرین ریلیز «New workflow» کاملاً موفق بوده است. بزرگ‌ترین شکاف نسخه، موتور Vendoredِ `ps5upload` است (`13.1.18` در برابر `v14.0.23`) که انتقال ۳۸ پچ اختصاصی Forge را می‌طلبد؛ **۲۵ مورد از این ۳۸ پچ با فایل‌های تغییریافتهٔ v14 همپوشانی دارند**، بنابراین جایگزینی یا rebase کورکورانه، خروجی FPKG/PlayGo/PS4 را به خطر می‌اندازد. Runtimeِ `ampr-emu-ng` دقیقاً به آخرین نسخهٔ پایدار (`v0.5.4`) به‌روز است.

چهار ارتقای امن/عملکردی معتبر و تأییدشده با CI: `zstd-sys` ← C zstd 1.6.0 (رفع `CVE-2026-124851`)، `zstd` 0.14.6 / `zstd-safe` 8.5.0، `blake3 1.8.9` (رفع out-of-bounds read)، `lz4_flex 0.14.2`، و `flate2 1.2.0` با حفظ backend پیش‌فرض `miniz_oxide`؛ همگی با `cargo fmt`، `cargo clippy -D warnings` و ۶۶۴ تست Release تأیید شدند (اجراهای `53107775014`، `53109815337`، `53111676851`، `53114860767` و CI `main` `53111670997` شامل ساخت payload PS5 و fsck). مهاجرت `ps5upload` به `v14.0.23` به‌دلیل ۲۵/۳۸ برخورد پچ و الزام تست کنسول، به مرحلهٔ بعدی موکول شده است؛ مطابق اصل اصلی مأموریت، کیفیت و سازگاری خروجی PS5 بر تازگی شمارهٔ نسخه‌ها مقدم است.

---

## 1. Scope & Methodology

1. Extracted exact versions from `Cargo.lock`, `Cargo.toml`, `vendor/README.md`, `vendor/ampr-emu-ng/VERSION`, and `crates/ps5-dump-forge-lz4/src/runtime.rs`.
2. Cloned `phantomptr/ps5upload` at `v13.1.18` (`377cf2470096f2066549250665aa4d5ac3717612`) and `v14.0.23` (`81dffbaba8d9d8835390a35fe358e4878fcca5d8`) and diffed `engine/crates/ps5upload-fpkg` and `engine/crates/ps5upload-pkg`.
3. Mapped all 39 patch files in `vendor/patches/` to the upstream v14 diff to quantify rebase overlap.
4. Checked official GitHub releases/tags for `phantomptr/ps5upload`, `quer3q/ampr-emu-ng`, `quer3q/ps5-dump-forge`, `facebook/zstd`, `gyscos/zstd-rs`, `lz4/lz4`, `rust-lang/flate2-rs`, and `BLAKE3-team/BLAKE3`.
5. Counted 664 unit tests across workspace crates and vendored crates; reviewed CI gates in `.github/workflows/ci.yml` and release gates in `.github/workflows/release.yml`.

**Environment constraints (important):** This sandbox has **no `rustc` / `cargo`**, and outbound network is limited to `github.com`, `codeload.github.com`, `api.github.com`, `registry.npmjs.org`, and `pypi.org`. Therefore no Rust build, `cargo test`, format conversion test, or `cargo update` (which requires crates.io checksums) could be executed locally. CI on GitHub Actions remains the validation path.

---

## 2. Master Engine Table

| Engine | Previous Version | Latest Stable | Selected Version | Official Repository | Changes | Performance | Compatibility | Tests | Result |
|---|---|---|---|---|---|---|---|---|---|
| **PS5Upload FPKG Engine** (`ps5upload-fpkg`) | `13.1.18` + 38 Forge patches | `v14.0.23` (2027-01-01) | **`13.1.18` (kept)** | https://github.com/phantomptr/ps5upload | None applied; v14 delta analysed (16 changed/new `src` files, 5 new modules) | v14 adds DLC/trophy/package helpers; not measured in Forge | 25/38 Forge patches overlap v14 files; high regression risk | 664 workspace tests (CI-gated, not run locally) | **Not upgraded** — needs Rust-equipped rebase + CI + console test |
| **PS5Upload PKG / UFS2 Engine** (`ps5upload-pkg`) | `13.1.18` | `v14.0.23` | **`13.1.18` (kept)** | https://github.com/phantomptr/ps5upload | None; v14 adds `addon_ids.rs`, `durable.rs` | Patch `0006` gives ~6× fewer syscalls on contiguous UFS2 reads | `0006` overflow checks required for forged `fs_size` | CI-gated | **Not upgraded** — dependent on FPKG rebase |
| **Kraken / PFS / PFSC / PlayGo / CNT / FIH / FFPKG / FFPFS / FFPFSC / exFAT** (inside vendored FPKG) | `13.1.18` + patches `0006`–`0040` | `v14.0.23` | **`13.1.18` + full patch series** | https://github.com/phantomptr/ps5upload | Patches preserved: sparse extents, entropy halves, decode speed, digest in memory, thread cap, cancellation, UFS2 range reads, PlayGo own layout (`0037`), PS4 PlayGo/trophies (`0038`), licence-only DLC (`0039`), two-digit PS4 trophy names (`0040`) | Proven optimizations retained (e.g. `0021`: 13.4 GB 7z 143 s → 22 s @ 314 MiB) | Output byte-for-byte compatible with previous Forge releases | CI `cargo test --workspace --locked --release`, `fsck.exfat` | **Preserved** |
| **ampr-emu-ng Runtime / `libSceAmpr.sprx`** | `v0.5.4` | `v0.5.4` (2026-12-17) | **`v0.5.4`** | https://github.com/quer3q/ampr-emu-ng | None needed | Embedded zstd-stored `.sprx`; SHA-256 pinned in `ps5-dump-forge-lz4` | Already latest stable; older runtimes recognized by pinned hashes only | Requires real PS5 console test | **Up to date ✅** |
| **zstd / zstd-safe / zstd-sys** | `0.13.3` / `7.3.0` / `2.1.2+zstd.1.5.7` (C 1.5.7) | `0.14.6` / `zstd-safe 8.5.0` / `zstd-sys 2.2.1+zstd.1.6.0` (C **1.6.0**) | **`0.14.6` / `8.5.0` / `2.2.1+zstd.1.6.0`** | https://github.com/gyscos/zstd-rs · https://github.com/facebook/zstd | `zstd = "0.14.6"` in `ps5-dump-forge-lz4`, `ps5-dump-forge-server`, `ps5-dump-forge-zstd` + `cargo update -p zstd --precise 0.14.6` (CVE-2026-124851 + C 1.6.0 memory-safety fixes + stack probing); no source changes needed | C 1.6.0 decoder hardening; zstd-safe 8 soundness fixes | Same compressed stream format; compiles and passes on PS5 payload build (main CI `53111670997`) | Maintenance run `53109815337` + `53114860767`: fmt + clippy `-D warnings` + 664 release tests ✅ | **Upgraded & verified ✅** |
| **lz4_flex / lz4-sys** | `0.14.0` / `1.11.1+lz4-1.10.0` | `0.14.2` (Rust) · C `v1.12.0` | **`0.14.2` / `1.11.1+lz4-1.10.0`** | https://github.com/lz4/lz4 · crates.io `lz4_flex` | `cargo update -p lz4_flex` applied (used only by vendored `ps5upload-fpkg` with `safe-encode`/`safe-decode`/`checked-decode`); `lz4-sys` unchanged — crates.io has no release bundling C lz4 1.12.0 yet | Stable LZ4 streaming | Wire format unchanged; PS5 `ps5-dump-forge-lz4` uses C `lz4-sys`, unaffected | Maintenance run `53111676851` + `53114860767`: fmt + clippy `-D warnings` + 664 release tests ✅ | **Rust wrapper upgraded & verified ✅ / C lib kept** |
| **flate2 / miniz_oxide** | `1.1.10` / `0.9.1` | `flate2 v1.2.0` | **`1.2.0` / `0.9.1`** | https://github.com/rust-lang/flate2-rs | `cargo update -p flate2 --precise 1.2.0` applied; default backend remains `miniz_oxide` | 1.2.0 state reuse + small-stream optimizations | **Red line:** patch `0001` still forbids enabling `zlib-rs` / `libdeflater` (PS5 SDK clang lacks AVX-VNNI / VPCLMULQDQ); `sirocco` added only as opt-in dependency | `53107775014`: fmt + clippy + 664 tests ✅ | **Upgraded & verified ✅** |
| **sevenz-rust2** | `0.24.0` | unverified (no crates.io access) | **`0.24.0`** | Paelli/sevenz-rust2 | None | Bound by `lzma-rust2` patch `0021` | Tested with patched `lzma-rust2` | CI-gated | **Preserved** |
| **lzma-rust2 (vendored)** | `0.22.0` + patch `0021` | unverified | **`0.22.0` + `0021`** | https://github.com/gyscos/lzma-rust2 | Patch `0021` bounds in-flight MT work units | 13.4 GB solid 7z: 143 s (1 thread) → 22 s (14 threads) @ 314 MiB | Required until upstream bounds the decoder itself | CI-gated | **Preserved (critical patch)** |
| **unrar_sys / ZIP / RAR / 7z archive layer** | `0.5.8` | unverified | **`0.5.8`** | crates.io (UnRAR) | None | Native UnRAR extraction | License files shipped in every release | CI-gated | **Preserved** |
| **blake3** | `1.8.7` | `1.8.9` | **`1.8.9`** | https://github.com/BLAKE3-team/BLAKE3 | `cargo update -p blake3 --precise 1.8.9` applied (fixes OOB reads in AVX2/AVX-512 asm) | Same algorithm output | Patch-level; `rayon` stays disabled (patch `0001` / PS5 payload) | `53107775014`: fmt + clippy + 664 tests ✅ | **Upgraded & verified ✅** |
| **aes / sha2 / sha3 / crc32fast / ring / rustls / ureq** | `0.9.3` / `0.11.0` / `0.12.0` / `1.5.6` / `0.17.14` / `0.23.46` / `3.5.0` | crates.io index | **`0.9.4` / `0.11.3` / `0.12.0` / `1.5.6` / `0.17.14` / `0.23.49` / `3.6.1`** | RustCrypto · crc32fast · ring · rustls · ureq | `cargo update` batch (`0193583`); `ureq` built with `rustls-no-provider` and `ring` installed as the process provider so no aws-lc-rs/cmake enters the PS5 payload | CRC-32C slicing-by-8 retained; rustls 0.23.49 deprecates `ring::default_provider` (no post-quantum) — allowed explicitly | FPKG integrity & TLS paths unchanged; PS5 payload build passes (`53145561800`) | `53137838625`: fmt + clippy `-D warnings` + 664 release tests ✅ | **Upgraded & verified ✅** |
| **Tauri / Tokio / Rayon / Serde / reqwest / time** | `2.12.1` / `1.53.2` / `1.12.0` / `1.0.229` / `0.13.5` / `0.3.45` | `tauri 2.13.1` needs rustc 1.92; this repo pins 1.100 | **`2.12.1` kept / `serde 1.0.230` upgraded** | respective upstreams | `serde`, `serde_json 1.0.158`, `thiserror 2.0.30`, `toml 1.2.3`, `unicode-normalization 0.1.26`, `anyhow 1.0.106`, `libc 0.2.192`, `cc 1.16.0`, `getrandom 0.4.4` in the batch; tauri family held (cargo resolves 2.13.1 down to 2.11.6 here, and the mixed family fails to compile) | Stable across desktop / PS5 payload / Android | Release `v0.7.3` passed end-to-end | CI (`53145561800`) + Android ARM64 Release (`53145561792`) ✅ | **Serde batch upgraded ✅ / Tauri held** |
| **Release / CI infrastructure** | `release.yml` fixed in PR #11 | — | **current** | this fork | Only Windows x86-64, PS5 ELF, Android ARM64 APK + `SHA256SUMS` + `payloads.json` + EN/FA changelog | Parallel 3-target release | `workflow_dispatch` run `53099053089` succeeded | `gh run view 53099053089` ✅ | **Verified ✅** |

---

## 3. PS5Upload v13.1.18 → v14.0.23 Delta Analysis

Cloned both tags; diff of `engine/crates/` shows **16 changed/new `src` files** in `ps5upload-fpkg`/`ps5upload-pkg`:

- Changed: `ampr_pack/pack.rs`, `build.rs`, `cnt_write.rs`, `ffpfsc.rs`, `lib.rs`, `lih.rs`, `pfsimage.rs`, `pkg_name.rs`, `playgo.rs`, `ps4_app_pkg.rs`, `ps4_merge.rs`, `ps4_pkg_write.rs`, `remote_source.rs`, `source.rs`, `stream.rs`, `pkg_name/tests.rs`.
- New modules: `dlc_unlocker.rs`, `languages.rs`, `ps4_trophy.rs` (FPKG); `addon_ids.rs`, `durable.rs` (PKG).
- Release notes v14.0.0–v14.0.23 are dominated by the PS5Upload desktop app and on-console helper (cloud sources, install-on-another-console, trophies UI, save-restore fix in 14.0.10, firmware 14.40/14.42 support), with engine-side additions such as addon-ID warnings for PS4 packages, durable downloads, and PS4 trophy handling.

**Patch collision map (mechanical file overlap):** 25 of 38 PS5Upload patches touch files modified in v14:

| Patches | Overlapping v14 files |
|---|---|
| `0001`, `0020` | `lib.rs` |
| `0002`, `0015`, `0026` | `build.rs`, `source.rs` |
| `0003`, `0004`, `0005`, `0011`, `0017`, `0022`, `0032` | `build.rs`, `stream.rs` (+ `cnt_write.rs`, `lib.rs`) |
| `0009`, `0033`, `0037` | `cnt_write.rs`, `playgo.rs`, `build.rs`, `stream.rs` |
| `0016`, `0019`, `0025` | `build.rs` |
| `0024` (test-trim) | 14 files |
| `0027` | `build.rs`, `playgo.rs` |
| `0028`, `0031` | `source.rs` |
| `0034`, `0035`, `0036`, `0038` | `ps4_pkg_write.rs`, `ps4_app_pkg.rs`, `ps4_merge.rs` |

`0037` (PlayGo own layout, derived from upstream `5f013ea` / v13.1.22) and `0038` (PS4 PlayGo/trophies, derived from `f2afea34`/#1179/#1222) are already ahead of the `v13.1.18` base and would need three-way reconciliation against v14's `playgo.rs` and `ps4_pkg_write.rs`.

---

## 4. Preserved Forge-Specific Patches (Do Not Remove)

All 39 files in `vendor/patches/` are intact (`0001`–`0040`, with `0021` belonging to `vendor/lzma-rust2`; `0039` is the licence-only DLC package and `0040` the two-digit PS4 trophy names, both synced from upstream `v0.7.4`). Non-negotiable items:

- **`0001-cargo-pins`**: keeps `edition = "2021"`, removes `flate2/zlib-rs` and `libdeflater` (PS5 payload SDK clang cannot compile libdeflate's AVX-VNNI / VPCLMULQDQ intrinsics), adds `test-support/test_tmp.rs`.
- **`0002` + `0003`**: `prepare`/`write_package` split for caller-owned output, `BuildRequest::production`, `env_overrides: false`, 256 MiB whole-file read cap.
- **`0005`**: `Error::Cancelled` semantics and cancellation checks on every block/stage.
- **`0006`**: UFS2 contiguous range reads + pointer-block cache + integer-overflow guards.
- **`0007`–`0018`, `0022`**: Kraken sparse extents, entropy halves, decode speed, digest-in-memory, thread cap, parallel write/sweep.
- **`0021`**: `Lzma2ReaderMt` bounded work-unit dispatch (memory leak prevention).
- **`0032`–`0040`**: delta build, DLC entitlement key, PS4 zlib PFSC, addcont service IDs, SFO rows/precheck, PlayGo own layout, PS4 PlayGo trophies, licence-only DLC package, two-digit PS4 trophy names.

`vendor/README.md` documents the exact regeneration procedure (pristine `v13.1.18` + patch series reproduces the vendored trees) and gate commands:
`cargo fmt -p ps5upload-fpkg -p ps5upload-pkg --check`, `cargo clippy -p ps5upload-fpkg -p ps5upload-pkg --all-targets`, `cargo test -p ps5upload-fpkg -p ps5upload-pkg --release`.

---

## 5. Performance & Integrity Optimizations Present

- **UFS2 range reads (`0006`)**: contiguous blocks coalesced; ~105 MB/s measured on a PS5 for an 87 GB `.ffpkg`→`.exfat` conversion; syscall count cut by ~6× per 64 KiB block.
- **Kraken (`0007`, `0010`, `0012`, `0013`, `0018`, `0022`)**: sparse zero extents, skip hopeless search, digest in memory, no encoder allocation churn.
- **LZMA2 MT (`0021`)**: 13.4 GB solid 7z from 143 s (1 thread) to 22 s (14 threads) with 314 MiB peak.
- **Cancellation (`0005`)**: checked per block, between sections, and before publishing output — prevents incomplete outputs.
- **Bounds/overflow**: whole-file read caps, `BlockOutOfRange` checks in UFS2, SFO row limits, PlayGo scenario size limits.

---

## 6. Test Matrix (Status & Limits)

| Category | Cases | Harness | Status |
|---|---|---|---|
| Formats | exFAT→FPKG/FFPKG/FFPFS/FFPFSC; FFPKG/FFPFS/FFPFSC→Folder; PKG→Folder; PS4 & PS5; Update/DLC | `cargo test --workspace --locked --release` (664 tests) + CI `fsck.exfat` | ⏸ Not run locally (no Rust toolchain) |
| Integrity | Hash/CRC/SHA-3 checks, header/metadata/offset/size checks, backward output compatibility, large & corrupt inputs | unit tests + fuzz targets (60 s/target in CI) | ⏸ CI-gated |
| Runtime / Console | `libSceAmpr.sprx` v0.5.4, payload loading, installing built FPKG on PS5 | Real PS5 console | ⛔ Impossible in this sandbox; **explicitly unverified** |
| Release | 3 targets + checksums + payloads.json + bilingual notes | `workflow_dispatch` `53099053089` | ✅ Passed |

---

## 7. Not Upgraded — Technical Reasons

| Item | Reason |
|---|---|
| `ps5upload` `13.1.18` → `v14.0.23` | 25/38 Forge patches collide with v14 sources; requires Rust-enabled three-way rebase, 664-test CI pass, format golden tests and PS5 console validation. Blind replacement would break FPKG/PlayGo/PS4 output. |

| C `lz4 1.12.0` | crates.io `lz4-sys` latest is `1.11.1+lz4-1.10.0`; no published binding bundles C lz4 1.12.0, so C library stays at 1.10.0. |
| `zlib-rs` / `libdeflater` | Intentionally excluded by patch `0001`: PS5 payload SDK clang lacks required AVX-VNNI / VPCLMULQDQ intrinsics. |
| `ampr-emu-ng` | Already `v0.5.4`, the latest stable release. |
| `sevenz-rust2` `0.24.0` (index shows up to `0.30.0`), `lzma-rust2` `0.22.0` (up to `0.27.0`), `unrar_sys` `0.5.8` (latest), crypto & infra crates | Deliberately not bumped: `lzma-rust2` carries patch `0021` (`Lzma2ReaderMt`) and is pinned with `sevenz-rust2`; major/minor 7z upgrades need separate rebase + 13.4 GB archive timing test. `unrar_sys`, crypto/infra already at latest observed versions. |
| Any `libSceAmpr.sprx` change | Requires real PS5 console verification; compile success alone is not acceptance. |

---

## 8. Applied Safe Upgrades (Verified via GitHub Actions Rust Runner)

Applied on 2027-01-01 in commit `fb47a09` via temporary Rust-equipped `workflow_dispatch` runner `53107775014` (removed afterwards via PR #16):

```bash
cargo update -p zstd-sys --precise 2.2.1+zstd.1.6.0   # C zstd 1.6.0, CVE-2026-124851
cargo update -p blake3 --precise 1.8.9                 # AVX2/AVX-512 OOB read fix
cargo update -p flate2 --precise 1.2.0                 # default backend stays miniz_oxide
# Verified on the same runner:
cargo fmt --all --check && cargo clippy --workspace --all-targets --locked -- -D warnings && cargo test --workspace --locked --release
```

Transitive lockfile updates: `crc32fast 1.5.2 → 1.5.6`, `constant_time_eq 0.4.2 → 0.6.2`, plus optional `sirocco 0.4.3` / `adler32furious 0.1.3` (not enabled; `flate2` keeps `miniz_oxide`).

**Guard:** ensure no feature unification enables `flate2/zlib-rs` (patch `0001`), and re-check the PS5 payload build (`scripts/release-ps5.sh`) after any lockfile change.

### 8.1 Second batch — 2027-01-01 (zstd wrapper + lz4_flex), temporary workflow `.github/workflows/engine-maintenance.yml` (removed after use)

| Run | Mode | Result | Change committed |
|---|---|---|---|
| `53109815337` | `zstd_014` | ✅ fmt + clippy `-D warnings` + 664 release tests | `zstd 0.13.3 → 0.14.6`, `zstd-safe 7.3.0 → 8.5.0`, `zstd-sys 2.2.1+zstd.1.6.0`; manifests in `ps5-dump-forge-lz4` (incl. build-deps), `ps5-dump-forge-server` (`cfg(target_env = "ps5")` + dev/build), `ps5-dump-forge-zstd` |
| `53111676851` | `lz4_upgrade` | ✅ fmt + clippy `-D warnings` + 664 release tests | `lz4_flex 0.14.0 → 0.14.2`; `lz4-sys` unchanged |
| `53114860767` | `lz4_check` | ✅ dry-run check | no changes (lockfile already at `lz4_flex 0.14.2`) |

Main CI `53111670997` then passed on `main` with the upgraded lockfile, including the `ps5` job (`scripts/release-ps5.sh` — full PS5 ELF build + `ps5/test-entry.sh`) and `fsck.exfat` / `fsck-ufs` / `fsck-macos`.

**Compatibility note:** `zstd 0.14.6` API changes noted in the audit (`with_prepared_dictionary` borrows the dictionary) did not require any Forge source edits because Forge does not call the prepared-dictionary API; the workspace compiled unchanged, so the previously deferred breaking upgrade was in practice source-compatible and is now applied. PS5 payload build still passes with patch `0001` intact (`zlib-rs`/`libdeflater` remain excluded).

**Run log note:** the `ps5` CI job is the build gate for the console ELF; actual console Runtime/Payload behaviour (AMPR runtime, PlayGo, payload update) remains untested on hardware as recorded in §6 and §7.

### 8.2 Third batch — 2027-01-01 (semver-compatible dependency refresh + upstream sync), temporary workflow removed via PR #37

| Run | Result | Notes |
|---|---|---|
| `53137838625` | ✅ fmt + clippy `-D warnings` + 664 release tests | Applies the audited semver-compatible batch to `Cargo.lock` (`0193583`): `aes 0.9.4`, `anyhow 1.0.106`, `cc 1.16.0`, `getrandom 0.4.4`, `libc 0.2.192`, `rustls 0.23.49`, `serde`/`serde_core`/`serde_derive 1.0.230`, `serde_json 1.0.158`, `sha2 0.11.3`, `thiserror 2.0.30`, `toml 1.2.3+spec-1.1.0`, `unicode-normalization 0.1.26`, `ureq 3.6.1` (+ `ureq-proto 0.7.3`). |
| `53137838317` | ❌ Android build failed | Cause: npm refresh had moved `@tauri-apps/api` to 2.13.0 / cli to 2.13.1 while the Rust crate stayed at `tauri 2.12.1`; `tauri android build` rejects mismatched major/minor. Fixed by reverting those two ranges to `~2.12.1` (PR #38), keeping the rest of the npm refresh (`vite 8.4.6`, `@vitejs/plugin-react 6.4.0`, `react`/`react-dom 19.3.1`, `@types/react 19.3.4`, `postcss 8.5.35`). |
| `53139978470` | ❌ CI `ps5` job failed (exit 101) | Cause: `ureq 3.6`'s `rustls` feature switches rustls's backend to **aws-lc-rs** (CHANGELOG: "Default to aws-lc-rs for rustls"), pulling `aws-lc-sys` + `cmake`; `cmake` is not in `ps5/Dockerfile` and aws-lc-sys does not build for the PS5 payload target. Fixed in PR #39: `ureq` now uses `rustls-no-provider` + `rustls-webpki-roots`, and `ring_provider()` installs *ring* as the process-wide rustls provider once before any agent (the Sony agent still names its own provider); `Cargo.lock` dropped `aws-lc-rs`, `aws-lc-sys`, `cmake`. |
| `53145561800` (`bbec164`) | ✅ `ps5` (full PS5 ELF build + entry test), `fsck`, `fsck-ufs`, `fuzz`, `test` on ubuntu/windows/ubuntu-arm/windows-arm all success; macOS jobs starved of runners (queued, auto-rerun by `retry.yml`, attempt 3) | Android ARM64 Release `53145561792` ✅ |

**Kept at `tauri 2.12.1`:** a plain `cargo update` or `cargo update -p tauri --precise 2.13.1` resolves this workspace **down** to `tauri 2.11.6` / `tauri-runtime 2.11.3` / `tauri-runtime-wry 2.11.4` / `wry 0.55.1` / `muda 0.19.3` / `tray-icon 0.24.2` (probe runs `53137165749`, `53137602112`), and that mixed family does not compile (`error[E0599]: no variant ... UnexpectedMenuKind`). Upgrading the tauri family needs `rustc >= 1.92` for `tauri 2.13.1` / `tauri-build 2.8.1` / `wry 0.58.3` / `tao 0.38.1` / `gtk 0.19` / `webkit2gtk 3.x` / `muda 0.22.3` / `tray-icon 0.27.0`; the repository pins `rust-version = "1.100"` in `Cargo.toml`, `rust-toolchain.toml`, `ps5/Dockerfile` and `scripts/test-freebsd.sh` (bumped together per `AGENTS.md`), so the family stays on 2.12.1 until that toolchain bump is done deliberately.

**Upstream sync (fork catch-up, PRs #23–#25):** the fork now carries upstream `431ebd6`, `0b80d35` and `b95ad31` (Make patch naming `patchName`, optional system file picker over `rfd 0.17.2` with all 12 locales, `retry.yml`; documentation/notice fixes). Fork adaptations: `pick_system` lives in `lib.rs` (the fork's 7-line `main.rs` is kept), `rfd` is a desktop-only target dependency, and the picker switch/transport hide the system picker on Android (SAF and Forge's own picker unchanged, `.fpkg` still listed).

### 8.3 Automatic upstream sync with the ARM64 APK as a hard gate (PRs #42–#43)

**Recorded rule (`FORK_RULES.md`, non-negotiable):** the fork must stay current with
`quer3q/ps5-dump-forge` **and** keep a current ARM64 (`arm64-v8a`) APK buildable at all times. No
later prompt or instruction relaxes either condition.

**Lock fix (PR #42, main `cf9e33b`):** the v0.7.4 sync had bumped `ureq-proto` to `0.7.4` while
keeping 0.7.3's checksum (a version-bump regex went too far). crates.io has no `ureq-proto 0.7.4`
and `ureq 3.6.1` requires `^0.7.3`, so cargo refused the lock
(`failed to select a version for the requirement ureq-proto = "^0.7.3" (locked to 0.7.4)`) and the
Android ARM64 build (`53177970278`) plus CI (`53177970240`) failed. Restored `ureq-proto 0.7.3`;
already usable from the same commit is fork-side tooling that keeps the bump correct (next item).

| Run | Result | Notes |
|---|---|---|
| `53177970278` | ❌ Android (main, `5d7328d`) | `ureq-proto` locked to a nonexistent 0.7.4. Fixed by PR #42 (`cf9e33b`). |
| `53179793262` | ✅ Android ARM64 Release (main, `cf9e33b`) | Verified end-to-end after the lock fix. |

**Sync pipeline (this change):**

| File | Purpose |
|---|---|
| `scripts/sync-upstream.sh` | One pass: fetch upstream + target branch, merge upstream in a temporary worktree, reconcile the entry point (upstream `main.rs` three-way merged into `lib.rs`, `main.rs` kept as the desktop shim), align versions, align `@tauri-apps/*` to the Rust `tauri` minor, repair + check the IPC surface, `cargo fmt`, build the frontend, build **and verify the ARM64 APK** (`scripts/release-android.sh`) before pushing, then a normal push that refuses if the branch moved. |
| `scripts/check-entrypoint.py` | Guards the IPC surface: declared commands, `generate_handler!`, `build.rs` `COMMANDS` and `capabilities/default.json` must agree; the 11 Android commands must be present; `--repair` aligns `build.rs` / capabilities after a merge. |
| `scripts/align-version.py` | `Cargo.toml` is the source of truth for `tauri.conf.json`, `package.json`, `package-lock.json` and the workspace blocks of both `Cargo.lock` files — only `ps5-dump-forge-*` packages, never other crates (the `ureq-proto` mistake cannot recur). |
| `scripts/align-tauri-npm.py` | Keeps `@tauri-apps/api` and `@tauri-apps/cli` on the Rust `tauri` minor (the Android build hard-fails past it, see `53137838317`). |
| `app/src-tauri/src/lib.rs.upstream-base` | Records the upstream SHA `lib.rs` was derived from (`519b13a`, v0.7.4). |
| `.github/workflows/upstream-sync.yml` | Rewritten: *Run workflow* (or the 6-hour schedule) checks upstream by SHA and the entry-point base, then runs the sync with the APK verification, and dispatches `release.yml` at the exact validated commit (`release.yml` gained a `source_ref` input and every checkout now builds that commit). |
| `FORK_RULES.md` | The two conditions, plus the fork-owned file list and the ADR of *why*. |

**Conflict policy encoded:** fork-owned files (the Android workflow, `release.yml`,
`release-android.sh`, `lib.rs`, `android.rs`, `android-overlay/**`, `tauri.android.conf.json`,
`build.rs`, the reports) keep the fork version; documentation conflicts are union-merged; anything
else that conflicts refuses the sync with the file list, leaving `main` untouched. The script also
asserts the APK-critical files and `mobile_entry_point` still exist and that no conflict markers
were committed.

**Simulated upstream tests (local):** an upstream that adds a command + `build.rs` + capability
(merged and reconciled once), bumps the workspace to 0.7.5 (versions aligned, `fuzz/Cargo.lock`
was the one file behind), adds README rows (union-merged, both sides kept), and bumps the tauri
crate + npm to 2.13 (npm aligned back to the Rust minor) all sync cleanly; a genuinely conflicting
source change correctly aborts before pushing. Idempotency verified: a second run reports
`has_update=false`.

**Documentation:** `README.ru.md` and `README.zh.md` gained the Android (ARM64) section and
platform-table row so all four READMEs stay in sync (`AGENTS.md`); `AGENTS.md` points at
`FORK_RULES.md`.

---

## 9. Migration Plan for PS5Upload v14.0.23

1. Create pristine worktree at `v14.0.23` using the procedure in `vendor/README.md`; regenerate the 38-patch series against it.
2. Resolve conflicts file-by-file, starting with `build.rs`, `stream.rs`, `source.rs`, `cnt_write.rs`, `playgo.rs`, `ps4_pkg_write.rs`; preserve `0001`, `0002`, `0003`, `0005`, `0006`, `0021`, `0037`, `0038` semantics verbatim.
3. Port genuinely useful v14 engine additions (e.g. `addon_ids`, `ps4_trophy`, `durable`) only where they do not alter Forge's FPKG byte layout.
4. Gate every rebased patch with `fmt`, `clippy -D warnings`, and `cargo test -p ps5upload-fpkg -p ps5upload-pkg --release`.
5. Run full workspace CI (`cargo test --workspace --locked --release`, `fsck.exfat`, fuzz), then format-conversion golden tests, then real-PS5 console tests before release.

---

## 10. Success Criteria — Honest Status

| Criterion | Status |
|---|---|
| All engines audited | ✅ Yes (§2, §3) |
| Newer valid versions identified | ✅ Yes (`v14.0.23`, `zstd 0.14.6`, `lz4_flex 0.14.2`, `zstd-sys 2.2.1`, `blake3 1.8.9`, `flate2 1.2.0`, `ampr-emu-ng v0.5.4`) |
| All compatible upgrades applied | ✅ **Yes** — batch 1: `zstd-sys 2.2.1+zstd.1.6.0`, `blake3 1.8.9`, `flate2 1.2.0` (`fb47a09`, `53107775014`); batch 2: `zstd 0.14.6` / `zstd-safe 8.5.0` (`53109815337`) and `lz4_flex 0.14.2` (`53111676851`); batch 3: 13 semver updates incl. `rustls 0.23.49`, `ureq 3.6.1`, `serde 1.0.230`, `sha2 0.11.3`, `toml 1.2.3` (`0193583`, `53137838625`); main CI `53111670997` and `53145561800` ✅ (tauri family intentionally held at 2.12.1, see §8.2) |
| Forge-specific patches preserved | ✅ Yes (all 39 intact, through `0040`) |
| Build successful | ✅ Upgraded lockfile verified by full `fmt` + `clippy -D warnings` + `cargo test --release` (`53107775014`, `53109815337`, `53111676851`); PS5 payload build in main CI `53111670997`; release `v0.7.3` (`53099053089`) passed |
| Existing tests successful | ✅ 664 `cargo test --release` + `cargo fmt` + `cargo clippy -D warnings` passed on upgraded lockfile (`53107775014`, `53109815337`, `53111676851`); main CI `53111670997` (test + ps5 + fsck) passed |
| Conversion outputs verified | ⏸ Not run (no fixtures / no Rust locally) |
| Untested limits stated explicitly | ✅ Yes (§6, §7) |
| Final report delivered | ✅ This file + `ENGINE_UPGRADE_STATUS.html` |

**Conclusion:** The audit and all compatible, verifiable dependency upgrades (including the previously deferred `zstd 0.14.x` wrapper) are **complete and CI-verified**. The `ps5upload v13.1.18 → v14.0.23` rebase (25/38 patch collisions) and real-PS5 console validation remain outstanding and are documented in §3 and §9; the mission is **not declared fully complete** until those are executed and verified on hardware, with PS5 output compatibility as the deciding criterion.

---
*Companion visual status report: `ENGINE_UPGRADE_STATUS.html`*
