# PS5 Dump Forge — پرامپت جامع و دوزبانهٔ بازسازی پروژه (فارسی / English)

> **نسخهٔ پایه (Baseline):** `11c3e4f` / Backup `2026-12-31` (تأییدشده روی Android ARM64، Windows، Linux، macOS و PS5 ELF)
> **مخزن:** `sarbazips-del/ps5-dump-forge-apk` (فورک‌شده از `quer3q/ps5-dump-forge`)

این سند یک پرامپت کامل و خودبسنده است تا هر هوش مصنوعی یا توسعه‌دهنده‌ای بتواند **PS5 Dump Forge** را از صفر تا همین سطح، همراه با تمام موتورهای خوانش/تبدیل، رابط کاربری دسکتاپ/موبایل/وب، ورک‌فلوهای بیلد و انتشار، و نسخهٔ اندروید ARM64 بازسازی کند.

---

## ۱. ساختار درختی کامل فایل‌ها و فولدرها (Complete File & Folder Tree)

```text
ps5-dump-forge-apk/
├── AGENTS.md
├── BACKUP_PROMPT.md
├── Cargo.lock
├── Cargo.toml                          # Workspace root (edition 2024, resolver 3, version 0.7.3)
├── DESIGN.md
├── LICENSE                             # GPL-3.0-or-later
├── README.md / README.fa.md / README.ru.md / README.zh.md
├── THIRD-PARTY-NOTICES.md
├── .github/workflows/
│   ├── android.yml                     # بیلد و امضای خودکار APK اندروید ARM64
│   ├── ci.yml                          # تست و بررسی CI دسکتاپ و فرانت‌اند
│   ├── release.yml                     # بیلد و انتشار تمام پلتفرم‌ها در GitHub Releases
│   └── upstream-sync.yml               # همگام‌سازی خودکار با پروژهٔ اصلی (SHA-based)
├── scripts/
│   ├── check-versions.sh               # تطبیق نسخه در Cargo.toml, tauri.conf.json, package.json
│   ├── make-payloads-json.sh           # ساخت payloads.json برای ps5-payload-manager
│   ├── release-android.sh              # بیلد، پچ، امضا و راستی‌آزمایی APK اندروید ARM64
│   ├── release-linux.sh                # بیلد AppImage لینوکس
│   ├── release-macos.sh                # بیلد DMG مک‌اواس
│   ├── release-ps5.sh                  # بیلد payload پی‌اس۵ (.elf)
│   └── release-windows.sh              # بیلد EXE ویندوز
├── ps5/
│   └── build.sh                        # بیلد Docker + ps5-payload-dev SDK برای PS5 ELF
├── app/
│   ├── index.html
│   ├── package.json / package-lock.json
│   ├── tsconfig.json / vite.config.ts
│   ├── scripts/                        # اسکریپت‌های smoke test و بررسی UI
│   │   ├── appcache.mjs / appcache.d.mts / smoke.mjs
│   │   └── check-{explorer,launcher,paths,peers,poller,shoulders,update,upload}.mjs
│   ├── src/                            # فرانت‌اند React 19 + TypeScript + Vite 8
│   │   ├── main.tsx / main-http.tsx    # نقطهٔ ورود Tauri و نسخهٔ HTTP (PS5/NAS)
│   │   ├── App.tsx / MobileNav.tsx     # ناوبری اصلی و ناوبری تطبیقی موبایل
│   │   ├── Connect.tsx / ConnectHelp.tsx / DeviceTabs.tsx / useConnectState.ts
│   │   ├── Edit.tsx / EditApply.tsx / EditChanges.tsx
│   │   ├── Files.tsx / FilesTabs.tsx / Picker.tsx / Storage.tsx / bookmarks.tsx
│   │   ├── Install.tsx / InstallDialog.tsx / installQueue.ts
│   │   ├── JobList.tsx / Queue.tsx / queueHeld.ts / jobs.ts
│   │   ├── Transfer.tsx / TransferPane.tsx / AndroidPermissionModal.tsx
│   │   ├── Settings.tsx / UpdateToast.tsx / diag.tsx / android.ts
│   │   ├── transport.ts / transport-tauri.tsx / transport-http.tsx / http-client.ts
│   │   ├── i18n.ts / locales/{ar,de,en,es,fa,fr,it,ja,ko,pt,ru,zh}.tsx
│   │   ├── build/{Build,backport,fields,formats,fromWorkbench,options,packs,ps4Update,ps4Whole,steps}.tsx|ts|css
│   │   └── workbench/{Workbench,Check,Compare,Dlc,Languages,MakePatch,Metadata,Patch,parts,store}.tsx|ts|css
│   └── src-tauri/
│       ├── Cargo.toml / build.rs / capabilities/default.json
│       ├── tauri.conf.json / tauri.android.conf.json / tauri.linux.conf.json
│       ├── icons/{32x32.png,128x128.png,128x128@2x.png,icon.icns,icon.ico}
│       ├── src/
│       │   ├── lib.rs                  # نقطهٔ ورود مشترک دسکتاپ و موبایل (#[tauri::mobile_entry_point])
│       │   ├── main.rs                 # باینری دسکتاپ
│       │   ├── android.rs              # پل JNI، SAF، All Files Access و اعلان‌های اندروید
│       │   ├── diag.rs                 # ثبت لاگ و گزارش خطای داخلی
│       │   ├── file_updater.rs / macos_updater.rs / self_update.rs
│       └── android-overlay/
│           ├── generate-icons.py       # تولید آیکون‌های mipmap اندروید
│           ├── patch-android-project.py# پچ پروژهٔ جنریت‌شدهٔ Android (ARM64, Manifest, Services)
│           └── app/src/main/
│               ├── res/xml/network_security_config.xml
│               └── java/io/github/quer3q/ps5dumpforge/
│                   ├── ForgeApplication.kt
│                   ├── ForgeAndroidPlugin.kt
│                   ├── ForgeJobService.kt
│                   ├── ForgeCrashLogger.kt
│                   └── CrashActivity.kt
├── crates/
│   ├── ps5-dump-forge-core/src/        # هستهٔ مرکزی: inspect, convert, extract, edit, install, transfer, preflight
│   ├── ps5-dump-forge-exfat/src/       # خواندن/ویرایش exFAT
│   ├── ps5-dump-forge-ufs2/src/        # خواندن UFS2 (FreeBSD/PS5)
│   ├── ps5-dump-forge-pfs/src/         # خواندن/ساخت/ویرایش PFS (PS4/PS5)
│   ├── ps5-dump-forge-fpkg/src/        # خواندن/ساخت/تأیید FPKG و FFPKG/FFPFS/FFPFSC
│   ├── ps5-dump-forge-patch/src/       # ساخت و اعمال پچ و بک‌پورت
│   ├── ps5-dump-forge-archive/src/     # استخراج جریانی ZIP, RAR, 7z و فایل‌های چندتکه
│   ├── ps5-dump-forge-lz4/src/         # فشرده‌سازی/بازگشایی LZ4 (AMPR/asset packs)
│   ├── ps5-dump-forge-zstd/src/        # فشرده‌سازی/بازگشایی Zstd
│   ├── ps5-dump-forge-server/src/      # سرور HTTP داخلی (پورت 8095)
│   ├── ps5-dump-forge-flink/src/       # پروتکل Flink/Connect برای انتقال مستقیم LAN
│   ├── ps5-dump-forge-smb/src/         # کلاینت SMB
│   ├── ps5-dump-forge-ftp/src/         # کلاینت FTP
│   ├── ps5-dump-forge-nfs/src/         # کلاینت/سرور NFS (v3/v4)
│   ├── ps5-dump-forge-ps5/src/         # باینری و سرور مخصوص PS5 ELF
│   ├── ps5-dump-forge-updater/src/     # آپدیت خودکار با بررسی SHA256SUMS
│   └── ps5-dump-forge-cli/src/         # رابط خط فرمان (CLI)
└── vendor/
    ├── ps5upload-fpkg/src/             # موتور سطح پایین FPKG/PFSC/exFAT/Kraken/PlayGo/PS4
    ├── ps5upload-pkg/src/              # خوانندهٔ PKG/PS3/UFS2
    ├── lzma-rust2/                     # کتابخانهٔ LZMA2
    └── patches/                        # پچ‌های اختصاصی (0001 تا 0038)
```

---

## ۲. ساختار کامل و دقیق موتورها و تبدیل و خوانش فایل‌ها (Engines, Reading & Conversion)

### A. لایهٔ خوانش منابع (Source Readers)
1. **پوشه‌های لوکال و شبکه‌ای (`core/scan.rs`, `core/inspect.rs`, `core/remote.rs`):**
   - تشخیص خودکار نوع منبع: پوشهٔ بازی PS5/PS4، فایل `.exfat`، `.ffpkg`، `.ffpfs`، `.ffpfsc`، `.pkg` (FPKG/PS4)، یا آرشیوهای `.zip` / `.rar` / `.7z` (حتی چندتکه).
   - خوانش از مسیرهای لوکال، SAF/Content URI در اندروید، و ریموت از طریق `smb`, `ftp`, `nfs` بدون نیاز به کپی کامل فایل قبل از پردازش.
2. **موتورهای فایل‌سیستم و ایمیج (`exfat`, `ufs2`, `pfs`, `fpkg`, `vendor/ps5upload-fpkg`):**
   - `ps5-dump-forge-exfat`: پارس جدول exFAT، `upcase_table`، نام‌های فایل و ویرایش درجا (`edit.rs`).
   - `ps5-dump-forge-ufs2`: خوانش بازه‌ای (range-read) پارتیشن‌های UFS2.
   - `ps5-dump-forge-pfs`: خوانش، رپ و ویرایش لایهٔ PFS (`image.rs`, `read.rs`, `wrap.rs`, `edit.rs`).
   - `ps5-dump-forge-fpkg`: مدیریت کانتینرهای `FFPKG` / `FFPFS` / `FFPFSC`، هدرهای `LIH`، درخت فایل (`tree.rs`)، مانت مجازی (`mount.rs`) و فایل‌های محافظت‌شده (`protected.rs`).
3. **موتور آرشیو (`ps5-dump-forge-archive`):**
   - استخراج جریانی (`stream.rs`) برای `zip.rs`, `rar.rs`, `sevenz.rs` و مدیریت فایل‌های چندقسمتی (`parts.rs`).

### B. لایهٔ تبدیل، فشرده‌سازی و ساخت خروجی (Conversion & Packing)
1. **تبدیل فرمت‌ها (`core/convert.rs`, `core/package.rs`, `core/ps4.rs`):**
   - تبدیل متقابل بین پوشه، `exfat`، `ffpkg`، `ffpfs`، `ffpfsc` و `FPKG` (PS4/PS5).
   - بررسی پیش‌نیازها (`preflight.rs`): فضای آزاد، محدودیت FAT32، هویت فایل و hard-link.
   - ساخت خودکار `param.json` / `eboot.bin` / `playgo` / `trophies` و امضای FSELF (`core/fself.rs`).
2. **فشرده‌سازی پک‌های دارایی (`lz4`, `zstd`, `core/lz4.rs`, `core/zstd_pack.rs`):**
   - ساخت و بازگشایی پک‌های `LZ4` (مبتنی بر `ampr_pack`) و `Zstd` با قوانین سفارشی (`rules.rs`) و ایندکس‌گذاری سریع.
3. **ویرایش، پچ و بک‌پورت (`core/edit*.rs`, `core/patch_build.rs`, `core/backport.rs`, `core/dlc.rs`):**
   - تغییر متادیتا، مدیریت زبان‌ها (`languages.rs`)، حذف/جایگزینی فایل‌ها، مقایسهٔ دو دامپ (`compare.rs`)، ساخت پچ دلتا و بک‌پورت SDK (`sdk.rs`).
4. **انتقال و نصب روی PS5 (`flink`, `server`, `core/install.rs`, `core/transfer.rs`):**
   - انتقال مستقیم LAN با پروتکل `Flink/Connect`، ارسال payload به `elfldr` (پورت `9021`)، و رابط وب داخلی روی پورت `8095`.

---

## ۳. ساختار کامل و دقیق ورک‌فلوها (GitHub Actions Workflows)

1. **`.github/workflows/android.yml` (`Android ARM64 Release`):**
   - اجرا روی `ubuntu-latest` با JDK 17، Android SDK 35، NDK `27.2.12479018` و Rust `aarch64-linux-android`.
   - اجرای `scripts/check-versions.sh` و `scripts/release-android.sh`.
   - خروجی: `dist/ps5-dump-forge-<ver>-android-arm64.apk` با بررسی تمام ۲۵ سمبل JNI و معماری `arm64-v8a`.
2. **`.github/workflows/release.yml` (`Release`):**
   - تریگر با تگ `v*` یا `workflow_dispatch`.
   - جاب‌های موازی: `macos` (DMG + CLI)، `windows` (EXE + CLI برای x86-64 و arm64)، `linux` (AppImage)، `linux-musl` (CLI استاتیک)، `ps5` (`scripts/release-ps5.sh` با Docker)، و `android` (ARM64 APK).
   - جاب `publish`: دانلود تمام آرتیفکت‌ها، تولید `SHA256SUMS` و `payloads.json` (`scripts/make-payloads-json.sh`) و انتشار فایل‌های تکی (بدون zip) در GitHub Releases.
3. **`.github/workflows/ci.yml` (`CI`):**
   - بررسی فرمت، lint، تست‌های Cargo و بیلد فرانت‌اند روی پلتفرم‌ها.
4. **`.github/workflows/upstream-sync.yml` (`Upstream Sync & Auto Release`):**
   - بررسی دوره‌ای `quer3q/ps5-dump-forge/main` بر اساس **Git SHA ancestry**، ادغام خودکار در صورت نبود تداخل، و ارسال تریگر `release.yml`.

---

## ۴. راهنمای بازسازی اندروید (Android Tauri 2 Checklist)
- ورودی Rust در `app/src-tauri/src/lib.rs` باید `#[cfg_attr(mobile, tauri::mobile_entry_point)] pub fn run()` باشد.
- `app/src-tauri/android-overlay/patch-android-project.py` پس از `tauri android init` اجرا شود تا `arm64-v8a`، مجوزهای `MANAGE_EXTERNAL_STORAGE` / `FOREGROUND_SERVICE_DATA_SYNC`، `usesCleartextTraffic="true"`، `ForgeJobService` و `CrashActivity` اعمال شوند.
- نسخه‌ها در `Cargo.toml`، `app/src-tauri/tauri.conf.json` و `app/package.json` همیشه یکسان (`X.Y.Z`) باشند.

---

## ۵. تم رابط کاربری و ساختار منوهای UI (UI Theme & Menu Structure)

### A. تم رابط کاربری (Dark Theme & Visual System)
- **پالت رنگ اصلی (`app/src/styles.css`, `app/index.html`):**
  - تم تاریک (Dark Mode) با رنگ پس‌زمینهٔ پایه `#0e0e15` (`meta name="theme-color"`) و `color-scheme: dark`.
  - کارت‌ها و پنل‌ها با حاشیهٔ ظریف، افکت‌های نوری (`glow.ts` و `source-card.css`)، و فونت سیستم/خوانا برای نمایش مسیرها، هش‌ها و پیشرفت عملیات.
  - پشتیبانی کامل از **۱۲ زبان** (از جمله راست‌به‌چپ **RTL** برای فارسی `fa` و عربی `ar` با `supportsRtl="true"` در اندروید).
- **واکنش‌گرایی دسکتاپ و موبایل (`app/src/mobile-nav.css`, `app/src/MobileNav.tsx`):**
  - در دسکتاپ: نوار ناوبری کامل در بالا/کنار همراه با تب‌های دستگاه (`DeviceTabs.tsx`) و صف کارها (`Queue.tsx`).
  - در موبایل/اندروید: نوار ناوبری تطبیقی پایین صفحه + منوی کشویی **More / بیشتر** (`MobileNav.tsx`) برای دسترسی راحت با لمس و پشتیبانی از چرخش صفحه (`configChanges` در `MainActivity`).

### B. ساختار کامل منوها و صفحات (UI Menus & Screens)
1. **Build / ساخت (`app/src/build/Build.tsx`):**
   - انتخاب منبع (پوشه، فایل ایمیج یا آرشیو)، انتخاب فرمت خروجی (`exfat`, `ffpkg`, `ffpfs`, `ffpfsc`, `FPKG`, `LZ4`, `Zstd` در `formats.ts` / `packs.tsx`)، تنظیمات پیشرفته (`options.tsx`)، ساخت پچ/بک‌پورت (`backport.tsx`) و ساخت پکیج PS4 (`ps4Whole.tsx`, `ps4Update.tsx`).
2. **Edit / ویرایش (`app/src/Edit.tsx`, `EditApply.tsx`, `EditChanges.tsx`):**
   - ویرایش درجا روی پوشه یا ایمیج، جایگزینی/حذف فایل‌ها (`replace.tsx`, `delete.tsx`)، پشتیبانی از Drag & Drop و مشاهدهٔ تغییرات قبل از اعمال.
3. **Workbench / میز کار (`app/src/workbench/Workbench.tsx`):**
   - ابزارهای تخصصی: بررسی سلامت (`Check.tsx`)، مقایسهٔ دو دامپ (`Compare.tsx`)، مدیریت متادیتا (`Metadata.tsx`)، مدیریت زبان‌ها (`Languages.tsx`)، مدیریت DLC (`Dlc.tsx`)، اعمال پچ (`Patch.tsx`) و ساخت پچ (`MakePatch.tsx`).
4. **Files / فایل‌ها (`app/src/Files.tsx`, `FilesTabs.tsx`, `Picker.tsx`, `Storage.tsx`):**
   - مرورگر فایل لوکال و شبکه‌ای (`SMB`, `FTP`, `NFS`)، مدیریت نشانک‌ها (`bookmarks.tsx`) و انتخاب پوشه/فایل در اندروید از طریق SAF یا `MANAGE_EXTERNAL_STORAGE`.
5. **Connect & Transfer / اتصال و انتقال (`app/src/Connect.tsx`, `Transfer.tsx`, `Install.tsx`):**
   - کشف خودکار دستگاه‌ها در شبکهٔ محلی (`Flink`)، جفت‌سازی (Pairing)، تست سرعت، ارسال مستقیم بازی یا payload به PS5 (`elfldr` پورت `9021`) و مدیریت صف نصب (`installQueue.ts`).
6. **Queue / صف کارها (`app/src/Queue.tsx`, `JobList.tsx`):**
   - نمایش پیشرفت لحظه‌ای، توقف/ادامهٔ صف (`queueHeld.ts`) و لغو عملیات.
7. **Settings / تنظیمات (`app/src/Settings.tsx`, `diag.tsx`, `AndroidPermissionModal.tsx`):**
   - انتخاب زبان (۱۲ زبان)، تنظیمات مجوزهای اندروید، بررسی آپدیت برنامه (`UpdateToast.tsx`)، و مشاهده/اشتراک‌گذاری لاگ‌های عیب‌یابی (`diag_read_logs` / `diag_share_logs`).

