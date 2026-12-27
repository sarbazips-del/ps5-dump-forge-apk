//! Persistent crash, panic, startup-breadcrumb, and section-level error logger.
//!
//! On Android:
//! - Writes directly to Android logcat (`PS5DumpForgeRust`) via `liblog.so`'s `__android_log_write`
//!   (no extra Rust crate required).
//! - Appends structured log lines to `FORGE_LOG_DIR/events.log` and `FORGE_EXT_LOG_DIR/events.log`
//!   (set by `ForgeApplication.onCreate()` BEFORE Rust loads).
//! - On panic or fatal startup error (`builder.build()` / `window.build()`), writes the full
//!   backtrace + context to `crash-latest.log` so `CrashActivity` displays it on screen.

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::path::PathBuf;
use std::sync::OnceLock;
use std::time::{SystemTime, UNIX_EPOCH};

static INSTALLED: OnceLock<()> = OnceLock::new();

#[cfg(target_os = "android")]
unsafe extern "C" {
    fn __android_log_write(
        prio: std::ffi::c_int,
        tag: *const std::ffi::c_char,
        text: *const std::ffi::c_char,
    ) -> std::ffi::c_int;
}

#[cfg(target_os = "android")]
fn logcat(level: &str, section: &str, msg: &str) {
    use std::ffi::CString;
    let prio = match level {
        "FATAL" => 7, // ANDROID_LOG_FATAL
        "ERROR" => 6, // ANDROID_LOG_ERROR
        "WARN" => 5,  // ANDROID_LOG_WARN
        "DEBUG" => 3, // ANDROID_LOG_DEBUG
        _ => 4,       // ANDROID_LOG_INFO
    };
    let tag = CString::new("PS5DumpForgeRust").unwrap();
    let body = format!("[{section}] {}", msg.replace('\0', " "));
    if let Ok(cbody) = CString::new(body) {
        unsafe {
            __android_log_write(prio, tag.as_ptr(), cbody.as_ptr());
        }
    }
}

#[cfg(not(target_os = "android"))]
fn logcat(level: &str, section: &str, msg: &str) {
    if level == "ERROR" || level == "FATAL" {
        eprintln!("[{level}] [{section}] {msg}");
    }
}

fn log_dirs() -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    for key in ["FORGE_LOG_DIR", "FORGE_EXT_LOG_DIR"] {
        if let Some(val) = std::env::var_os(key)
            && !val.is_empty()
        {
            dirs.push(PathBuf::from(val));
        }
    }
    dirs
}

fn utc_epoch_ms() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0)
}

fn append_line(file_name: &str, line: &str) {
    for dir in log_dirs() {
        let _ = fs::create_dir_all(&dir);
        let path = dir.join(file_name);
        if let Ok(mut f) = OpenOptions::new().create(true).append(true).open(&path) {
            let _ = f.write_all(line.as_bytes());
            let _ = f.flush();
        }
    }
}

fn write_full(file_name: &str, content: &str) {
    for dir in log_dirs() {
        let _ = fs::create_dir_all(&dir);
        let path = dir.join(file_name);
        if let Ok(mut f) = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&path)
        {
            let _ = f.write_all(content.as_bytes());
            let _ = f.flush();
        }
    }
}

/// Logs a structured diagnostic event to logcat and persistent log files.
pub fn log(section: &str, level: &str, message: &str, detail: &str) {
    let level_up = level.to_ascii_uppercase();
    let mut line = format!(
        "[epoch_ms={}] [{}] [rust.{}] {}",
        utc_epoch_ms(),
        level_up,
        section,
        message.replace('\n', " ")
    );
    if !detail.trim().is_empty() {
        line.push_str("\n  DETAIL: ");
        line.push_str(&detail.trim().replace('\n', "\n  "));
    }
    line.push('\n');
    logcat(&level_up, section, &format!("{message} {detail}"));
    append_line("events.log", &line);
}

pub fn info(section: &str, message: &str) {
    log(section, "INFO", message, "");
}

pub fn warn(section: &str, message: &str, detail: &str) {
    log(section, "WARN", message, detail);
}

pub fn error(section: &str, message: &str, detail: &str) {
    log(section, "ERROR", message, detail);
}

/// Records a fatal Rust error or panic to `crash-latest.log`, `events.log`, and logcat.
pub fn fatal(section: &str, title: &str, detail: &str) -> String {
    let backtrace = std::backtrace::Backtrace::force_capture();
    let report = format!(
        "=== PS5 DUMP FORGE RUST FATAL REPORT ===\n\
         Epoch ms: {}\n\
         Section: rust.{section}\n\
         Title: {title}\n\
         Target: {}/{} ({})\n\n\
         --- Details ---\n\
         {detail}\n\n\
         --- Backtrace ---\n\
         {backtrace}\n",
        utc_epoch_ms(),
        std::env::consts::OS,
        std::env::consts::ARCH,
        env!("CARGO_PKG_VERSION"),
    );
    logcat("FATAL", section, &format!("{title}\n{detail}"));
    write_full("crash-latest.log", &report);
    append_line(
        "events.log",
        &format!(
            "[epoch_ms={}] [FATAL] [rust.{section}] {title}\n",
            utc_epoch_ms()
        ),
    );
    report
}

/// Installs the global Rust panic hook once, as early as possible on startup.
pub fn install() {
    INSTALLED.get_or_init(|| {
        let prev = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            let thread = std::thread::current();
            let thread_name = thread.name().unwrap_or("unnamed");
            let location = info
                .location()
                .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
                .unwrap_or_else(|| "unknown location".into());
            let payload = if let Some(s) = info.payload().downcast_ref::<&str>() {
                (*s).to_string()
            } else if let Some(s) = info.payload().downcast_ref::<String>() {
                s.clone()
            } else {
                "non-string panic payload".into()
            };
            fatal(
                "panic",
                &format!("Rust panic on thread '{thread_name}': {payload}"),
                &format!("Location: {location}\nPayload: {payload}"),
            );
            prev(info);
        }));
        info("startup", "Diagnostic logger & panic hook installed");
    });
}
