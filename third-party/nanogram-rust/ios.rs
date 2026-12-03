// Crate root of the iOS app's single Rust archive (BUILD: //third-party/nanogram-rust:nanogram_rust_archive). The Mac's
// Cargo crate (src/lib.rs) links the first three; iOS also links the dictation libraries. Linking a crate is enough:
// its #[no_mangle] C exports stay in the staticlib.
extern crate mtproto_engine_ffi;
extern crate tinyasr;
extern crate tinylid;
extern crate tlottie;
extern crate wallet_engine;
