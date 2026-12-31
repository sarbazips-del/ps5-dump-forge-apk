//! The system's own open dialog, for `Picker.tsx` on desktop.
//!
//! Android keeps Forge's picker and its native storage buttons. The Android stub keeps the
//! command and capability schema identical across targets without linking `rfd` or GTK.

#[cfg(not(target_os = "android"))]
use std::future::Future;
use std::path::PathBuf;
#[cfg(not(target_os = "android"))]
use std::pin::Pin;

#[cfg(not(target_os = "android"))]
use rfd::{AsyncFileDialog, FileHandle};
#[cfg(not(target_os = "android"))]
use tauri::Manager;
use tauri::WebviewWindow;

#[cfg(not(target_os = "android"))]
type Picked = Pin<Box<dyn Future<Output = Option<Vec<PathBuf>>> + Send>>;

#[cfg(not(target_os = "android"))]
fn one(f: impl Future<Output = Option<FileHandle>> + Send + 'static) -> Picked {
    Box::pin(async move { f.await.map(|h| vec![h.path().to_path_buf()]) })
}

/// `kind`: `file`, `files`, `folder` or `either` (a file or a folder, macOS only). `None`: cancelled.
#[tauri::command]
pub async fn pick_system(
    window: WebviewWindow,
    kind: String,
    title: String,
    extensions: Option<Vec<String>>,
    start: Option<PathBuf>,
) -> Result<Option<Vec<PathBuf>>, String> {
    #[cfg(target_os = "android")]
    {
        let _ = (window, kind, title, extensions, start);
        Err("The system file picker is unavailable on Android".to_string())
    }
    #[cfg(not(target_os = "android"))]
    {
        let (tx, rx) = std::sync::mpsc::channel::<Result<Picked, String>>();
        let app = window.app_handle().clone();
        // The dialog is made on the main thread and awaited off it.
        let picked = tauri::async_runtime::spawn_blocking(move || {
            // A folder that is gone would keep the dialog from opening on Windows.
            let start = start.filter(|p| p.is_dir());
            app.run_on_main_thread(move || {
                let mut dialog = AsyncFileDialog::new().set_title(&title).set_parent(&window);
                if let Some(start) = start {
                    dialog = dialog.set_directory(start);
                }
                if let Some(mut ext) = extensions {
                    // GTK matches a filter's case.
                    if cfg!(target_os = "linux") {
                        ext.extend(ext.clone().iter().map(|e| e.to_uppercase()));
                    }
                    dialog = dialog.add_filter(&title, &ext);
                }
                let _ = tx.send(match kind.as_str() {
                    "file" => Ok(one(dialog.pick_file())),
                    "folder" => Ok(one(dialog.pick_folder())),
                    "files" => {
                        let f = dialog.pick_files();
                        Ok(Box::pin(async move {
                            let all = f.await?;
                            Some(all.iter().map(|h| h.path().to_path_buf()).collect())
                        }))
                    }
                    #[cfg(target_os = "macos")]
                    "either" => Ok(one(dialog.pick_file_or_folder())),
                    _ => Err(format!("no system dialog for {kind}")),
                });
            })
            .map_err(|e| e.to_string())?;
            let dialog = rx.recv().map_err(|e| e.to_string())??;
            Ok::<_, String>(tauri::async_runtime::block_on(dialog))
        });
        picked.await.map_err(|e| format!("internal error: {e}"))?
    }
}
