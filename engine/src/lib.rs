pub mod api;
// The bridge generator owns the binary codec and its internal unwraps.
#[allow(clippy::unwrap_used)]
mod frb_generated;
mod samples;
