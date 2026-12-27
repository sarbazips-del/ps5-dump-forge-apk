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
    "android_pick_file",
    "android_pick_folder",
    "android_export_output",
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
];

fn main() {
    // Android Bionic exposes pthread APIs from libc and does not ship libpthread.so.
    // unrar_sys 0.5.8 nevertheless emits -lpthread unconditionally. Supply an empty
    // archive in this package's build output so the linker can satisfy that legacy
    // library name; the actual pthread symbols resolve from Bionic libc.
    #[cfg(target_os = "android")]
    {
        use std::{env, fs, path::PathBuf};

        let out_dir = PathBuf::from(env::var_os("OUT_DIR").expect("OUT_DIR is set by Cargo"));
        let pthread_stub = out_dir.join("libpthread.a");
        fs::write(&pthread_stub, b"!<arch>\n").expect("write Android pthread compatibility archive");
        println!("cargo:rustc-link-search=native={}", out_dir.display());

        // unrar_sys bundles C++ objects and deliberately does not choose a C++ runtime.
        println!("cargo:rustc-link-lib=static=c++_static");
        // Request 16 KB ELF PT_LOAD alignment for Android 15+ devices.
        println!("cargo:rustc-link-arg=-Wl,-z,max-page-size=16384");
        println!("cargo:rerun-if-env-changed=ANDROID_NDK_HOME");
    }

    tauri_build::try_build(Attributes::new().app_manifest(AppManifest::new().commands(COMMANDS)))
        .expect("tauri build script failed");
}
