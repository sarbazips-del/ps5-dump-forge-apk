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
    "pick_system",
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
    "android_request_all_files",
    "diag_read_logs",
    "diag_write_event",
    "diag_clear_logs",
    "diag_share_logs",
];

fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("android") {
        // Android Bionic folds pthreads into libc; provide an empty stub archive for
        // unrar_sys's -lpthread, and copy ONLY libc++_static.a + libc++abi.a into the
        // private search dir (never add the NDK sysroot dir itself, because that also
        // contains static libc.a which breaks getauxval() inside a shared .so).
        let out = std::path::PathBuf::from(std::env::var_os("OUT_DIR").unwrap());
        let stub_dir = out.join("android-stubs");
        std::fs::create_dir_all(&stub_dir).expect("create android-stubs dir");
        std::fs::write(stub_dir.join("libpthread.a"), b"!<arch>\n")
            .expect("write libpthread.a stub");
        println!("cargo:rustc-link-search=native={}", stub_dir.display());

        // unrar_sys compiles 47 C++ files with `-stdlib=libc++` and `.cpp_link_stdlib(None)`.
        // Link libc++_static + libc++abi statically into libps5_dump_forge_gui_lib.so so no
        // C++ ABI / RTTI symbols (e.g. _ZTVN10__cxxabiv116__enum_type_infoE) are left undefined
        // at Android dlopen() time, and no separate libc++_shared.so is required in the APK.
        let hosts = [
            "linux-x86_64",
            "darwin-x86_64",
            "darwin-arm64",
            "windows-x86_64",
        ];
        for env_key in ["ANDROID_NDK_HOME", "NDK_HOME", "ANDROID_NDK_ROOT"] {
            if let Some(ndk) = std::env::var_os(env_key) {
                let triple = match std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() {
                    Ok("aarch64") => "aarch64-linux-android",
                    Ok("arm") => "arm-linux-androideabi",
                    Ok("x86_64") => "x86_64-linux-android",
                    Ok("x86") => "i686-linux-android",
                    _ => "aarch64-linux-android",
                };
                for host in hosts {
                    let lib_dir = std::path::PathBuf::from(&ndk)
                        .join("toolchains/llvm/prebuilt")
                        .join(host)
                        .join("sysroot/usr/lib")
                        .join(triple);
                    if lib_dir.join("libc++_static.a").is_file() {
                        for archive in ["libc++_static.a", "libc++abi.a"] {
                            std::fs::copy(lib_dir.join(archive), stub_dir.join(archive))
                                .expect("copy NDK libc++ archive");
                        }
                        break;
                    }
                }
                break;
            }
        }
        println!("cargo:rustc-link-lib=static=c++_static");
        println!("cargo:rustc-link-lib=static=c++abi");
    }
    tauri_build::try_build(Attributes::new().app_manifest(AppManifest::new().commands(COMMANDS)))
        .expect("tauri build script failed");
}
