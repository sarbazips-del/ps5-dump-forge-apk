# قواعد تغییرناپذیر فورک (Fork Rules — Do Not Override)

This fork (`sarbazips-del/ps5-dump-forge-apk`) adds a native **ARM64 Android build** to
`quer3q/ps5-dump-forge`. Two conditions hold at all times, in every change, every prompt and every
instruction — no later request can relax them:

> **۱. همگام‌بودن با پروژهٔ اصلی:** the fork must stay able to sync with `quer3q/ps5-dump-forge`
> (no permanent divergence that blocks a merge, and every upstream release reachable).
>
> **۲. ساخت APK اندروید ARM64 (`arm64-v8a`):** a current ARM64 release APK must always be buildable
> from the fork's `main` — every upstream sync, dependency change or workflow edit keeps that true.

When the two pull apart (an upstream change that conflicts with the Android port), the conflict is
resolved so that **both** remain true; neither may be dropped for the other's convenience. If that
is not possible automatically, the change stops instead of pushing a broken state.

---

## قواعد (English summary)

1. **Upstream current + APK buildable, together.** No change may trade one for the other. A sync
   that breaks the ARM64 build is not "done"; an APK built from a stale fork is not "done" either.
2. **Android entry point lives in `app/src-tauri/src/lib.rs`.** Upstream's `app/src-tauri/src/main.rs`
   shell is reconciled into it by a three-way merge; `main.rs` stays the 6-line desktop shim that
   calls `ps5_dump_forge_gui_lib::run()`. `app/src-tauri/src/lib.rs.upstream-base` records the
   upstream SHA `lib.rs` was derived from — it is updated by every sync.
3. **The APK is built and verified before a sync is pushed.** `scripts/sync-upstream.sh` runs
   `scripts/release-android.sh` (arm64-v8a only, ELF checks, JNI symbols, manifest, signing) and
   refuses to push if it fails. A push that cannot build the APK never happens.
4. **One button, automatic.** `.github/workflows/upstream-sync.yml` (Actions > *Upstream Sync &
   Auto Release* > *Run workflow*, or the 6-hour schedule) merges upstream, reconciles the entry
   point, aligns versions, repairs and checks the IPC surface, builds and verifies the APK, pushes,
   and dispatches `release.yml` at that exact commit.
5. **`@tauri-apps/api` and `@tauri-apps/cli` never exceed the Rust `tauri` minor.**
   `scripts/align-tauri-npm.py` keeps them on it; the Android build hard-fails otherwise.
6. **Rust stays pinned at 1.100.0 everywhere** (`rust-toolchain.toml`, `rust-version`,
   `ps5/Dockerfile`, `scripts/test-freebsd.sh`). Bump all together or not at all.
7. **Fork-owned files win on conflict:** `.github/workflows/android.yml`,
   `.github/workflows/release.yml`, `.github/workflows/upstream-sync.yml`,
   `scripts/release-android.sh`, `app/src-tauri/src/lib.rs`, `app/src-tauri/src/android.rs`,
   `app/src-tauri/android-overlay/**`, `app/src-tauri/tauri.android.conf.json`,
   `app/src-tauri/build.rs`, `ENGINE_UPGRADE_REPORT.md`, `ENGINE_UPGRADE_STATUS.html`,
   `BACKUP_PROMPT.md`. Documentation conflicts are union-merged (both sides kept).
8. **Fork features preserved:** `.fpkg` accepted wherever `.pkg` is (`library.rs` `is_pkg`,
   `ps4.rs` `is_ps4_pkg`, `convert.rs` `Kind`), `revealPath`, the Android/UI layer, the bilingual
   (English + Persian) docs and reports, and the whole `vendor/patches/` series (never replaced by
   fork code — a `vendor/` change is a new numbered patch plus `vendor/README.md`).
9. **Reports follow every verified change** (`ENGINE_UPGRADE_REPORT.md` and
   `ENGINE_UPGRADE_STATUS.html`); README changes go into all four files (en/fa/ru/zh).
10. **`scripts/check-entrypoint.py`** guards the IPC surface: commands, `generate_handler!`,
    `build.rs`'s `COMMANDS` and `capabilities/default.json` must agree, and the Android commands
    (`android_*`, `diag_*`) must be present. `--repair` fixes a drift after a merge; a leftover
    disagreement, a duplicate, or a lost mobile entry point fails the sync.

## چرا این قواعد

The fork's only reason to exist is the Android build. Every automatic upstream sync risks
overwriting the entry point (`main.rs` in upstream vs `lib.rs` in the fork) or the workflows and
scripts the APK depends on — the history shows exactly that: a native "Sync fork" merge replaced
`main.rs` and left the Android entry point unreconciled, and an npm `@tauri-apps` bump past the
Rust minor broke the APK. These rules encode the fixes so they cannot be lost again.
