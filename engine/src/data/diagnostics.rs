//! Read-only support probes and separately opted-in local issue counts.
//! Diagnostic access must never create or migrate a library.
mod issues;
mod library;
mod runtime;
mod source;

pub use issues::issue_counts;
pub use library::library_diagnostics;
pub(super) use library::require_restore;
pub use runtime::runtime_diagnostics;
pub use source::source_diagnostics;

const LIMIT: &str = "diagnostics.limit";
const UNAVAILABLE: &str = "diagnostics.unavailable";
