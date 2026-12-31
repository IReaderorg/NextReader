//! Approved, read-only artwork. Full source bytes only leave the engine for
//! an explicit library save or an older client using the original API.
use super::{HttpTransport, SourceContext, SourceInstaller, sha256_hex, source_guard, transport};
use crate::data::{
    telemetry::{Layer, Metrics},
    trace_scope,
};
use omnira_source_host::http::{HttpBroker, RawHttpResponse};
use std::sync::LazyLock;
use std::time::{Duration, Instant};

mod cache;
#[cfg(test)]
mod tests;

static CACHE: LazyLock<cache::Cache> = LazyLock::new(cache::Cache::default);
const UNAVAILABLE: &str = "cover.unavailable";
const PREVIEW_TIMEOUT: Duration = Duration::from_secs(30);

/// Only transient catalog thumbnails and disk cover cache. Saved covers belong to the library.
pub fn cover_cache_size(db: &str, clear: bool) -> Result<u32, String> {
    if db.is_empty() {
        return Err(UNAVAILABLE.into());
    }
    let _guard = source_guard();
    let ram = CACHE.library_bytes(&sha256_hex(db.as_bytes()), clear);
    #[cfg(not(test))]
    let disk = std::path::Path::new(db)
        .parent()
        .and_then(|parent| parent.join("wasm_sources").to_str().map(str::to_owned))
        .map(|dir| cache::disk_stats(&dir, clear).1)
        .unwrap_or(0);
    #[cfg(test)]
    let disk = 0u32;
    Ok(ram.saturating_add(disk))
}

/// Inspect or clear both in-memory thumbnails and `<dir>/state/cover_cache` on disk.
pub fn cover_cache_stats(dir: &str, clear: bool) -> Result<(u32, u32), String> {
    if dir.is_empty() {
        return Err(UNAVAILABLE.into());
    }
    let _guard = source_guard();
    let (disk_count, disk_bytes) = cache::disk_stats(dir, clear);
    let (ram_count, ram_bytes) = CACHE.all_memory_stats(clear);
    if clear {
        return Ok((0, 0));
    }
    // Disk cache stores thumbnails persisted from RAM; avoid double-counting when
    // disk entries already exist, while still surfacing RAM-only entries.
    Ok((disk_count.max(ram_count), disk_bytes.max(ram_bytes)))
}

// Store neither the location of the library nor private URLs or cookies.
#[derive(Clone, PartialEq, Eq)]
struct Key {
    library: String,
    source: String,
    session: String,
}

struct Request<'a> {
    dir: &'a str,
    id: &'a str,
    expected: Option<&'a str>,
    image: &'a str,
    transport: &'a dyn HttpTransport,
}

fn source_key(dir: &str, id: &str) -> String {
    sha256_hex(format!("{dir}\0{id}").as_bytes())
}

pub(super) fn invalidate(dir: &str, id: &str) {
    CACHE.invalidate(&source_key(dir, id));
}

/// A cache hit requires the same library, install, approved image URL and
/// cookie session. Neither URLs nor credentials enter the shelf.
pub(super) fn cached_artwork(
    db: &str,
    dir: &str,
    selection: &super::WasmSourceSelection,
    image: &str,
) -> Result<Option<Vec<u8>>, String> {
    let request = Request {
        dir,
        id: &selection.source_id,
        expected: Some(&selection.expected_sha256),
        image,
        transport: transport(),
    };
    let key = request.key(db)?;
    Ok(CACHE.cached(&key).map(|bytes| bytes.to_vec()))
}

pub(super) fn preview(
    db: &str,
    dir: &str,
    id: &str,
    expected: &str,
    image: &str,
) -> Result<Option<Vec<u8>>, String> {
    if db.is_empty() || expected.is_empty() {
        return Err(UNAVAILABLE.into());
    }
    let request = Request {
        dir,
        id,
        expected: Some(expected),
        image,
        transport: transport(),
    };
    Ok(CACHE.preview(&request, db)?.map(|bytes| bytes.to_vec()))
}

pub(super) fn fetch(dir: &str, id: &str, image: &str) -> Result<Vec<u8>, String> {
    let request = Request {
        dir,
        id,
        expected: None,
        image,
        transport: transport(),
    };
    let (session, context) = {
        let _guard = source_guard();
        request.session(true)?
    };
    if let Some(cached) = cache::disk_load(dir, id, image, false) {
        let _guard = source_guard();
        request.check(&session)?;
        return Ok(cached);
    }
    let downloaded = request
        .download(&session, context, &|| true)
        .and_then(|bytes| crate::data::cover::source_cover(bytes, false).map_err(|_| UNAVAILABLE));
    let bytes = match downloaded {
        Ok(bytes) => {
            cache::disk_store(dir, id, image, false, &bytes);
            bytes
        }
        Err(err) => match cache::disk_load(dir, id, image, true) {
            Some(thumb) => thumb,
            None => return Err(err.into()),
        },
    };
    let _guard = source_guard();
    request.check(&session)?;
    Ok(bytes)
}

impl Request<'_> {
    fn session(&self, verify_binary: bool) -> Result<(String, SourceContext), &'static str> {
        SourceInstaller::new(self.dir)
            .cover_session(self.id, self.expected, self.image, verify_binary)
            .map_err(|_| UNAVAILABLE)
    }

    fn key(&self, db: &str) -> Result<Key, &'static str> {
        Ok(Key {
            library: sha256_hex(db.as_bytes()),
            source: source_key(self.dir, self.id),
            session: self.session(false)?.0,
        })
    }

    fn check(&self, expected: &str) -> Result<(), &'static str> {
        if self.session(false)?.0 != expected {
            return Err(UNAVAILABLE);
        }
        Ok(())
    }

    fn thumbnail(
        &self,
        session: &str,
        current: &(dyn Fn() -> bool + Sync),
    ) -> Result<Vec<u8>, &'static str> {
        let context = {
            let _guard = source_guard();
            let (now, context) = self.session(true)?;
            if now != session || !current() {
                return Err(UNAVAILABLE);
            }
            context
        };
        let bytes = self.download(session, context, current)?;
        if !current() {
            return Err(UNAVAILABLE);
        }
        crate::data::cover::source_cover(bytes, true).map_err(|_| UNAVAILABLE)
    }

    fn download(
        &self,
        session: &str,
        context: SourceContext,
        current: &(dyn Fn() -> bool + Sync),
    ) -> Result<Vec<u8>, &'static str> {
        let mut context = context;
        let limits = context.limits;
        let budget = if self.expected.is_some() {
            PREVIEW_TIMEOUT
        } else {
            limits.deadline
        };
        let trace = trace_scope::begin(self.dir, Layer::Source, "source_cover");
        let checked = CheckedTransport {
            request: self,
            session,
            current,
            deadline: Instant::now() + budget,
        };
        #[cfg(not(test))]
        const ALLOW_PUBLIC_COVER_CDNS: bool = true;
        #[cfg(test)]
        const ALLOW_PUBLIC_COVER_CDNS: bool = false;
        let result = HttpBroker::new(&checked, &context.policy, &mut context.cookies)
            .with_limits(budget, limits.max_response_bytes, limits.max_redirects)
            .with_user_agent(context.user_agent.as_deref())
            .with_public_cover_redirects(ALLOW_PUBLIC_COVER_CDNS)
            .fetch_cover(self.image)
            .map_err(|_err| {
                #[cfg(not(test))]
                eprintln!(
                    "[omnira.cover] fetch failed for source '{}': {_err}",
                    self.id
                );
                UNAVAILABLE
            });
        if let Some(trace) = trace {
            trace.finish(
                result.as_ref().err().map(|_| "unavailable"),
                Metrics {
                    response_bytes: result.as_ref().ok().map(|bytes| bytes.len() as u64),
                    ..Metrics::default()
                },
            );
        }
        result
    }
}

/// Check the installed permissions before each hop, including redirects.
/// A blocked socket cannot extend the total operation by another full timeout.
struct CheckedTransport<'a> {
    request: &'a Request<'a>,
    session: &'a str,
    current: &'a (dyn Fn() -> bool + Sync),
    deadline: Instant,
}

impl HttpTransport for CheckedTransport<'_> {
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        {
            let _guard = source_guard();
            if !(self.current)() {
                return Err(UNAVAILABLE.into());
            }
            self.request.check(self.session)?;
        }
        let remaining = self
            .deadline
            .checked_duration_since(Instant::now())
            .ok_or(UNAVAILABLE)?;
        self.request.transport.send_once(
            url,
            method,
            headers,
            body,
            remaining.min(timeout),
            max_bytes,
        )
    }
}
