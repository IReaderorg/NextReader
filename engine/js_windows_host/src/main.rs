//! Stdio is reserved exclusively for framed IPC. Fail closed on unsupported platforms.
fn main() -> std::process::ExitCode {
    #[cfg(windows)]
    match nextreader_js_windows_host::run() {
        Ok(()) => return std::process::ExitCode::SUCCESS,
        Err(error) => {
            #[cfg(debug_assertions)]
            eprintln!("source supervisor stopped: {:?}", error.kind());
            let _ = error;
        }
    }
    std::process::ExitCode::FAILURE
}
