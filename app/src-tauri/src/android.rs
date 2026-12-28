//! Android native bridge over Tauri 2's built-in mobile plugin (`ForgeAndroidPlugin.kt`).
//! Handles Storage Access Framework (SAF), persisted document URI permissions, external/USB OTG
//! storage discovery, foreground job service notifications, wake lock coordination, and intents.

use std::collections::HashSet;
use std::ffi::c_void;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, OnceLock};
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};
use tauri::plugin::{Builder as PluginBuilder, PluginHandle, TauriPlugin};
use tauri::{AppHandle, Manager, Wry};

const PLUGIN_PACKAGE: &str = "io.github.quer3q.ps5dumpforge";
const PLUGIN_CLASS: &str = "ForgeAndroidPlugin";

pub(crate) struct AndroidBridge(pub PluginHandle<Wry>);

/// Global handle used only by the JNI cancel callback from `ForgeJobService` notification actions.
static APP_HANDLE: OnceLock<Mutex<Option<AppHandle>>> = OnceLock::new();
/// Last progress notification timestamp (epoch ms) to avoid flooding Android's NotificationManager.
static LAST_NOTIFY_MS: AtomicU64 = AtomicU64::new(0);

fn now_ms() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

pub(crate) fn init_plugin() -> TauriPlugin<Wry> {
    PluginBuilder::new("forge-android")
        .setup(|app, api| {
            crate::diag::info("plugin", "Registering ForgeAndroidPlugin");
            match api.register_android_plugin(PLUGIN_PACKAGE, PLUGIN_CLASS) {
                Ok(handle) => {
                    app.manage(AndroidBridge(handle));
                    let cell = APP_HANDLE.get_or_init(|| Mutex::new(None));
                    if let Ok(mut guard) = cell.lock() {
                        *guard = Some(app.clone());
                    }
                    crate::diag::info("plugin", "ForgeAndroidPlugin registered OK");
                }
                Err(e) => {
                    crate::diag::error(
                        "plugin",
                        "ForgeAndroidPlugin registration failed",
                        &format!("{e:#}"),
                    );
                }
            }
            Ok(())
        })
        .build()
}

/// Called directly from `ForgeAndroidPlugin.nativeCancelJob(long jobId)` via JNI when the user
/// taps "Cancel" on the Android foreground service notification.
#[unsafe(no_mangle)]
pub extern "C" fn Java_io_github_quer3q_ps5dumpforge_ForgeAndroidPlugin_nativeCancelJob(
    _env: *mut c_void,
    _class: *mut c_void,
    job_id: i64,
) {
    if job_id <= 0 {
        return;
    }
    let Some(cell) = APP_HANDLE.get() else {
        return;
    };
    let app = cell.lock().ok().and_then(|g| g.clone());
    if let Some(app) = app
        && let Some(state) = app.try_state::<crate::AppState>()
        && let Some(jobs) = state.jobs.get()
    {
        jobs.cancel(job_id as u64);
    }
}

fn call(app: &AppHandle, method: &str, payload: Value) -> Result<Value, String> {
    let bridge = app
        .try_state::<AndroidBridge>()
        .ok_or_else(|| "Android bridge is not initialized".to_string())?;
    bridge
        .0
        .run_mobile_plugin::<Value>(method, payload)
        .map_err(|e| format!("{method}: {e}"))
}

pub(crate) fn storage_info(app: &AppHandle) -> Result<Value, String> {
    call(app, "getStorageInfo", json!({}))
}

pub(crate) fn pick_folder(app: &AppHandle) -> Result<Value, String> {
    call(app, "pickFolder", json!({}))
}

pub(crate) fn pick_file(app: &AppHandle, extensions: Option<Vec<String>>) -> Result<Value, String> {
    call(
        app,
        "pickFile",
        json!({ "extensions": extensions.unwrap_or_default() }),
    )
}

pub(crate) fn forget_saf_uri(app: &AppHandle, uri: String) -> Result<Value, String> {
    call(app, "forgetSafUri", json!({ "uri": uri }))
}

pub(crate) fn open_app_settings(app: &AppHandle) -> Result<(), String> {
    call(app, "openAppSettings", json!({})).map(|_| ())
}

pub(crate) fn request_notifications(app: &AppHandle) -> Result<Value, String> {
    call(app, "requestNotifications", json!({}))
}

pub(crate) fn request_all_files(app: &AppHandle) -> Result<Value, String> {
    call(app, "requestAllFilesAccess", json!({}))
}

pub(crate) fn open_url(app: &AppHandle, url: &str) -> Result<(), String> {
    call(app, "openUrl", json!({ "url": url })).map(|_| ())
}

pub(crate) fn diag_read_logs(app: &AppHandle) -> Result<Value, String> {
    call(app, "diagReadLogs", json!({}))
}

pub(crate) fn diag_write_event(
    app: &AppHandle,
    section: &str,
    level: &str,
    message: &str,
    detail: &str,
) -> Result<Value, String> {
    call(
        app,
        "diagWriteEvent",
        json!({
            "section": section,
            "level": level,
            "message": message,
            "detail": detail,
        }),
    )
}

pub(crate) fn diag_clear_logs(app: &AppHandle) -> Result<Value, String> {
    call(app, "diagClearLogs", json!({}))
}

pub(crate) fn diag_share_logs(app: &AppHandle) -> Result<Value, String> {
    call(app, "diagShareLogs", json!({}))
}

pub(crate) fn show_fatal_crash(app: &AppHandle, title: &str, detail: &str) {
    let _ = call(
        app,
        "showFatalCrash",
        json!({
            "title": title,
            "detail": detail,
        }),
    );
}

pub(crate) fn notify_job_start(app: &AppHandle, job_id: u64, title: &str) {
    LAST_NOTIFY_MS.store(0, Ordering::Relaxed);
    let _ = call(
        app,
        "jobStarted",
        json!({
            "jobId": job_id as i64,
            "title": title,
        }),
    );
}

pub(crate) fn notify_job_progress(
    app: &AppHandle,
    job_id: u64,
    title: &str,
    stage: &str,
    done: u64,
    total: u64,
) {
    let now = now_ms();
    let prev = LAST_NOTIFY_MS.load(Ordering::Relaxed);
    // Throttle updates to at most ~2 Hz so Android never drops notifications under heavy I/O.
    if done < total && now.saturating_sub(prev) < 500 {
        return;
    }
    LAST_NOTIFY_MS.store(now, Ordering::Relaxed);
    let _ = call(
        app,
        "jobProgress",
        json!({
            "jobId": job_id as i64,
            "title": title,
            "stage": stage,
            "done": done as i64,
            "total": total as i64,
        }),
    );
}

pub(crate) fn notify_job_done(app: &AppHandle, job_id: u64, title: &str, ok: bool, detail: &str) {
    let _ = call(
        app,
        "jobFinished",
        json!({
            "jobId": job_id as i64,
            "title": title,
            "ok": ok,
            "detail": detail,
        }),
    );
}

/// Best default root folder on Android without requiring unrestricted filesystem access.
pub(crate) fn default_home(app: &AppHandle) -> Option<PathBuf> {
    if let Ok(info) = storage_info(app) {
        if let Some(p) = info
            .get("primaryExternalFiles")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            let pb = PathBuf::from(p);
            if pb.is_dir() {
                return Some(pb);
            }
        }
        if let Some(p) = info
            .get("primaryStorage")
            .and_then(Value::as_str)
            .filter(|s| !s.is_empty())
        {
            let pb = PathBuf::from(p);
            if std::fs::read_dir(&pb).is_ok() {
                return Some(pb);
            }
        }
    }
    app.path().app_data_dir().ok()
}

/// Storage roots visible inside Forge's own picker on Android:
/// - App-specific external files directories (internal, SD card, USB OTG; always writable)
/// - Resolved SAF tree grant paths (persisted via `takePersistableUriPermission`)
/// - Shared primary storage and mounted removable volumes when readable by the OS
pub(crate) fn storage_roots(app: &AppHandle) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    let mut push = |p: PathBuf| {
        if p.as_os_str().is_empty() {
            return;
        }
        if std::fs::read_dir(&p).is_err() {
            return;
        }
        let key = dunce::canonicalize(&p).unwrap_or_else(|_| p.clone());
        if seen.insert(key) {
            out.push(p);
        }
    };

    if let Ok(info) = storage_info(app) {
        if let Some(arr) = info.get("externalFilesDirs").and_then(Value::as_array) {
            for v in arr {
                if let Some(s) = v.as_str() {
                    push(PathBuf::from(s));
                }
            }
        }
        if let Some(arr) = info.get("safGrants").and_then(Value::as_array) {
            for g in arr {
                if let Some(s) = g.get("path").and_then(Value::as_str) {
                    push(PathBuf::from(s));
                }
            }
        }
        if let Some(arr) = info.get("removableVolumes").and_then(Value::as_array) {
            for v in arr {
                if let Some(s) = v.as_str() {
                    push(PathBuf::from(s));
                }
            }
        }
        if let Some(s) = info.get("primaryStorage").and_then(Value::as_str) {
            let base = PathBuf::from(s);
            for sub in ["Download", "Documents", "PS5"] {
                push(base.join(sub));
            }
            push(base);
        }
    }

    // Fallbacks if plugin query had nothing yet.
    for fallback in [
        "/storage/emulated/0/Download",
        "/storage/emulated/0/Documents",
        "/storage/emulated/0",
    ] {
        push(PathBuf::from(fallback));
    }

    if let Ok(entries) = std::fs::read_dir("/storage") {
        for entry in entries.flatten() {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if name != "emulated" && name != "self" {
                push(entry.path());
            }
        }
    }

    if let Ok(data) = app.path().app_data_dir() {
        push(data);
    }

    out
}

/// Protected directories on Android (mirrors `home_dir` protection on desktop).
pub(crate) fn protected_dirs(app: &AppHandle) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    if let Ok(data) = app.path().app_data_dir() {
        dirs.push(data);
    }
    if let Some(home) = default_home(app)
        && !dirs.contains(&home)
    {
        dirs.push(home);
    }
    dirs
}
