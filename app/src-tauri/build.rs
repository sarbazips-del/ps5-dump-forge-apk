use tauri_build::{AppManifest, Attributes};

/// The app's own commands; each gets an `allow-<command>` permission that
/// `capabilities/default.json` grants. Anything not listed is denied.
const COMMANDS: &[&str] = &[
    "inspect",
    "host_tree",
    "pack_estimate",
    "edit_check",
    "languages",
    "existing_targets",
    "default_output",
    "generated_output",
    "start_job",
    "cancel_job",
    "queue_hold",
    "queue_held",
    "stale_parts",
    "delete_path",
    "move_path",
    "list_dir",
    "free_space",
    "home_folder",
    "bundled_ng_version",
    "local_roots",
    "reveal",
    "open_repo",
    "update_target",
    "open_update",
    "install_update",
    "quit_app",
    "connect_state",
    "connect_pair",
    "connect_probe",
    "connect_pair_cancel",
    "connect_approve",
    "connect_forget",
    "connect_discover_start",
    "connect_discover_stop",
    "connect_nas_save",
    "connect_nas_forget",
    "connect_cancel_job",
    "connect_install",
    "connect_payload_install",
    "connect_payload_send",
    "connect_speed_test",
    "connect_speed_test_cancel",
    "android_storage_info",
    "android_pick_folder",
    "android_pick_file",
    "android_forget_saf_uri",
    "android_open_app_settings",
    "android_request_notifications",
    "diag_read_logs",
    "diag_write_event",
    "diag_clear_logs",
    "diag_share_logs",
];

fn main() {
    // Android Bionic folds pthreads into libc; provide an empty stub archive for unrar_sys's -lpthread.
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        let out = std::path::PathBuf::from(std::env::var_os("OUT_DIR").unwrap());
        let stub_dir = out.join("android-stubs");
        std::fs::create_dir_all(&stub_dir).expect("create android-stubs dir");
        std::fs::write(stub_dir.join("libpthread.a"), b"!<arch>\n")
            .expect("write libpthread.a stub");
        println!("cargo:rustc-link-search=native={}", stub_dir.display());
    }
    tauri_build::try_build(Attributes::new().app_manifest(AppManifest::new().commands(COMMANDS)))
        .expect("tauri build script failed");
}
