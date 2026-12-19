//! Read-only support information. The ordinary library opener creates and
//! upgrades schemas, so an integrity probe must use its own connection.
mod library;
mod runtime;
mod source;

pub use library::library_diagnostics;
pub(super) use library::require_restore;
pub use runtime::runtime_diagnostics;
pub use source::source_diagnostics;

const LIMIT: &str = "diagnostics.limit";
const UNAVAILABLE: &str = "diagnostics.unavailable";
