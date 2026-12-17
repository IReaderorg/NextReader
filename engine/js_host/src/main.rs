//! Protocol harness only. Production callers must provide OS-level containment.
use std::{io, process::ExitCode};

fn main() -> ExitCode {
    match nextreader_js_host::serve(io::stdin().lock(), io::stdout().lock()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(_) => ExitCode::FAILURE,
    }
}
