//! Desktop binary entry point; mobile targets enter `ps5_dump_forge_gui_lib::run` directly.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    ps5_dump_forge_gui_lib::run();
}
