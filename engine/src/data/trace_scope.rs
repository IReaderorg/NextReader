//! Synchronous engine calls share the current operation on this thread.
//! A task crossing a thread boundary must explicitly carry a child span.
//! Suppressing an entire scope also avoids repeated file probes when off.
use super::telemetry::{Layer, Metrics, Trace};
use std::{cell::RefCell, path::Path};

enum Scope {
    Ambient,
    Suppressed,
    Active(Trace),
}

thread_local! {
    static CURRENT: RefCell<Scope> = const { RefCell::new(Scope::Ambient) };
}

struct Guard(Option<Scope>);
impl Drop for Guard {
    fn drop(&mut self) {
        if let Some(old) = self.0.take() {
            CURRENT.set(old);
        }
    }
}

pub fn during<T>(trace: Option<&Trace>, run: impl FnOnce() -> T) -> T {
    let next = match trace {
        Some(parent) => Scope::Active(parent.child(Layer::Engine, "other")),
        None => Scope::Suppressed,
    };
    let _reset = Guard(Some(CURRENT.replace(next)));
    run()
}

/// Both library.sqlite3 and the managed wasm_sources directory live under
/// the profile. Never attach a nested call for a different profile.
pub fn begin(db_or_sources_dir: &str, layer: Layer, operation: &str) -> Option<Trace> {
    CURRENT.with_borrow(|scope| {
        if matches!(scope, Scope::Suppressed) {
            return None;
        }
        let root = Path::new(db_or_sources_dir).parent()?;
        if root.as_os_str().is_empty() {
            return None;
        }
        match scope {
            Scope::Active(parent) => parent
                .in_profile(root)
                .then(|| parent.child(layer, operation)),
            Scope::Ambient => Trace::start(root, None, layer, operation),
            Scope::Suppressed => None,
        }
    })
}

pub fn measure<T>(
    db_or_sources_dir: &str,
    layer: Layer,
    operation: &str,
    run: impl FnOnce() -> Result<T, String>,
) -> Result<T, String> {
    let trace = begin(db_or_sources_dir, layer, operation);
    let result = during(trace.as_ref(), run);
    if let Some(trace) = trace {
        trace.finish(
            result.as_ref().err().map(String::as_str),
            Metrics::default(),
        );
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::telemetry::{self, Level};

    #[test]
    fn nested_scopes_restore_even_on_unwind_and_cannot_mix_profiles() {
        let temp = tempfile::tempdir().expect("profile");
        let db = temp.path().join("library.sqlite3");
        let path = db.to_str().expect("path");
        telemetry::configure(temp.path(), Level::Timings).expect("enable");
        let parent = Trace::start(temp.path(), None, Layer::Http, "shelf").expect("trace");
        during(Some(&parent), || {
            assert!(begin("wrong/folder", Layer::Database, "shelf").is_none());
            assert!(
                std::panic::catch_unwind(|| during(None, || {
                    assert!(begin(path, Layer::Database, "shelf").is_none());
                    panic!("exercise cleanup");
                }))
                .is_err()
            );
            let err = measure(path, Layer::Database, "shelf", || {
                Err::<(), _>("collection.busy".into())
            });
            assert_eq!(err, Err("collection.busy".into()));
        });
        let rows = telemetry::events(temp.path(), Some(parent.id())).expect("records");
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].error.as_deref(), Some("busy"));
        let ambient = begin(path, Layer::Engine, "history").expect("ambient");
        assert_ne!(ambient.id(), parent.id());
    }
}
