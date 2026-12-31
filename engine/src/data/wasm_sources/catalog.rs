//! Fetch metadata and every chapter page with one checked installation. The
//! GUI can display the result without saving. The CLI commits the same result
//! under the final installation guard using the normal revision-checked write.
use super::{
    WasmBookDetails, WasmInstalledSource, WasmSourceCatalog, WasmSourceSelection, host,
    source_guard, source_write_guard, verified_marker,
};
use crate::data::{linked::updates, telemetry::Layer, trace_scope};
use crate::domain::{
    linked::{LinkedChapter, LinkedDetails, MAX_CHAPTERS, parse_url},
    migration::{self, MigrationRepository, RefreshResult, RefreshTarget},
};
use omnira_source_host::repository::{CatalogSession, SourceInstaller};
use omnira_source_sdk::protocol::{BookDetails, ChapterPage, SourceRequest, SourceResponse};
use std::collections::HashSet;
use std::time::{Duration, Instant};

#[cfg(test)]
mod tests;

const LIMIT: &str = "catalog.limit";
const INVALID: &str = "catalog.invalid";
const STALE: &str = "catalog.stale";
const UNAVAILABLE: &str = "catalog.unavailable";
const VERIFICATION: &str = "catalog.verification";
#[cfg(test)]
const MAX_PAGES: u32 = 100;
#[cfg(not(test))]
const MAX_PAGES: u32 = 10_000;
#[cfg(test)]
const MAX_TEXT: usize = 16 * 1024 * 1024;
#[cfg(not(test))]
const MAX_TEXT: usize = 256 * 1024 * 1024;
const MAX_DURATION: Duration = Duration::from_secs(1800);

// The v1 SDK permits a free-form publication label. Keep the original label
// on WasmBookDetails. Only known states should replace saved metadata.
pub(super) fn publication_status(label: Option<&str>) -> Option<u32> {
    let label = label?.trim();
    if label.len() > 32 {
        return None;
    }
    match label.to_ascii_lowercase().as_str() {
        "ongoing" => Some(1),
        "completed" => Some(2),
        "licensed" => Some(3),
        "publishing finished" => Some(4),
        "cancelled" | "canceled" => Some(5),
        "hiatus" | "on hiatus" => Some(6),
        _ => None,
    }
}

impl From<BookDetails> for WasmBookDetails {
    fn from(details: BookDetails) -> Self {
        Self {
            key: details.key,
            title: details.title,
            author: details.author,
            description: details.description,
            cover_url: details.cover_url,
            status: details.status,
            genres: details.genres,
        }
    }
}

fn check_key(key: &str) -> Result<(), String> {
    if key.len() > 4096 {
        return Err(LIMIT.into());
    }
    if key.trim().is_empty() || key.chars().any(char::is_control) {
        return Err(INVALID.into());
    }
    Ok(())
}

fn collect_pages(
    mut load: impl FnMut(u32) -> Result<ChapterPage, String>,
) -> Result<Vec<LinkedChapter>, String> {
    let mut chapters = Vec::new();
    let mut seen = HashSet::new();
    let mut remaining = MAX_TEXT;
    let mut stale_pages: u32 = 0;
    for page in 1..=MAX_PAGES {
        let batch = load(page)?;
        let before = chapters.len();
        for row in batch.chapters {
            check_key(&row.key)?;
            if !seen.insert(row.key.clone()) {
                continue;
            }
            if chapters.len() >= MAX_CHAPTERS || row.title.len() > 2048 {
                return Err(LIMIT.into());
            }
            if row.title.contains('\0') {
                return Err(INVALID.into());
            }
            remaining = remaining
                .checked_sub(row.key.len() + row.title.len())
                .ok_or(LIMIT)?;
            chapters.push(LinkedChapter {
                uploaded_at_ms: row.date_upload.filter(|date| *date > 0),
                title: row.title,
                url: row.key,
            });
        }
        if page > 1 && chapters.len() == before {
            stale_pages += 1;
        } else {
            stale_pages = 0;
        }
        if !batch.has_next_page || stale_pages >= 3 {
            return Ok(chapters);
        }
    }
    // A nonterminal last page is never a successful partial refresh.
    Err(LIMIT.into())
}

pub(super) fn execution_error(error: &str, origins: &[String], gui: bool) -> String {
    let mapped = match verified_marker(error, origins.iter().map(String::as_str)) {
        Some(marker) if gui => marker,
        Some(_) => VERIFICATION.into(),
        None if error == "page.incomplete" => INVALID.into(),
        None if gui && error.starts_with("source.") => {
            omnira_source_host::runtime::guest_code(error).to_owned()
        }
        None => UNAVAILABLE.into(),
    };
    if mapped != error && !error.is_empty() {
        eprintln!("[omnira.catalog] error -> {mapped}: {error}");
    }
    mapped
}

pub(in crate::data) fn fetch(
    book_key: &str,
    execute: impl FnMut(SourceRequest) -> Result<SourceResponse, String>,
) -> Result<WasmSourceCatalog, String> {
    fetch_with_changes(book_key, None, execute)
}

/// Same input checks and complete catalog as an interactive fetch. The
/// author CLI supplies its own isolated, in-memory guest session.
#[cfg(feature = "cli-dev")]
pub fn reader_catalog(
    book_key: &str,
    execute: impl FnMut(SourceRequest) -> Result<SourceResponse, String>,
) -> Result<WasmSourceCatalog, String> {
    check_key(book_key)?;
    fetch(book_key, execute)
}

pub(in crate::data) fn fetch_with_changes(
    book_key: &str,
    changes: Option<Vec<LinkedChapter>>,
    mut execute: impl FnMut(SourceRequest) -> Result<SourceResponse, String>,
) -> Result<WasmSourceCatalog, String> {
    let SourceResponse::BookDetails { details } = execute(SourceRequest::BookDetails {
        book_key: book_key.to_owned(),
    })?
    else {
        return Err(INVALID.into());
    };
    check_key(&details.key)?;
    if details.title.len() > 4096
        || details.author.as_ref().is_some_and(|s| s.len() > 4096)
        || details
            .description
            .as_ref()
            .is_some_and(|s| s.len() > 64 * 1024)
        || details.cover_url.as_ref().is_some_and(|s| s.len() > 4096)
        || details.status.as_ref().is_some_and(|s| s.len() > 4096)
        || details.genres.len() > 256
        || details.genres.iter().any(|s| s.len() > 512)
    {
        return Err(LIMIT.into());
    }
    let chapters = match changes {
        Some(chapters) => chapters,
        None => collect_pages(|page| {
            match execute(SourceRequest::Chapters {
                book_key: details.key.clone(),
                page: Some(page),
            })? {
                SourceResponse::ChapterPage { page } => Ok(page),
                _ => Err(INVALID.into()),
            }
        })?,
    };
    Ok(WasmSourceCatalog {
        publication_status: publication_status(details.status.as_deref()),
        info: details.into(),
        chapters,
    })
}

pub(in crate::data) fn check_linked_origin(
    book_key: &str,
    origins: &[String],
) -> Result<(), String> {
    let book = parse_url(book_key).map_err(|_| STALE)?;
    let book_host = book.host_str().unwrap_or_default().to_ascii_lowercase();
    let book_norm = book_host.strip_prefix("www.").unwrap_or(&book_host);
    let matched = origins.iter().any(|base| {
        parse_url(base).ok().is_some_and(|candidate| {
            let host = candidate
                .host_str()
                .unwrap_or_default()
                .to_ascii_lowercase();
            let norm = host.strip_prefix("www.").unwrap_or(&host);
            candidate.scheme() == book.scheme()
                && candidate.port_or_known_default() == book.port_or_known_default()
                && norm == book_norm
        })
    });
    if !matched {
        return Err(STALE.into());
    }
    Ok(())
}

enum Access<'a> {
    Interactive(Option<&'a WasmInstalledSource>),
    Linked(Option<&'a [String]>),
    Refresh(&'a str, &'a RefreshTarget, Option<&'a [String]>),
    Recovery(&'a WasmSourceSelection, &'a super::jobs::Job),
}

/// A failed catalog may retain cacheable reads, never edits to the session.
/// Called under the publication guard after verifying the original snapshot.
fn can_keep_responses(
    installer: &SourceInstaller,
    source_id: &str,
    context: &omnira_source_host::runtime::SourceContext,
) -> bool {
    if context.http_cache.is_empty()
        || !installer
            .checked_settings(source_id)
            .is_ok_and(|settings| settings == context.settings)
    {
        return false;
    }
    let stored = installer.load_cookies(source_id);
    matches!(
        (serde_json::to_vec(&stored), serde_json::to_vec(&context.cookies)),
        (Ok(before), Ok(after)) if before == after
    )
}

fn with_catalog<R>(
    dir: &str,
    source_id: &str,
    expected_sha256: &str,
    book_key: &str,
    access: Access<'_>,
    cancelled: &dyn Fn() -> bool,
    publish: impl FnOnce(
        WasmSourceCatalog,
        Option<updates::Checkpoint>,
        CatalogSession,
    ) -> Result<R, String>,
) -> Result<R, String> {
    let started = Instant::now();
    let remaining = || {
        MAX_DURATION
            .checked_sub(started.elapsed())
            .ok_or("catalog.timeout")
    };
    let checkpoint = || -> Result<(), String> {
        if cancelled() {
            return Err("catalog.cancelled".into());
        }
        remaining()?;
        Ok(())
    };
    checkpoint()?;
    check_key(book_key)?;
    let allow_adult = matches!(access, Access::Interactive(_));
    let foreground_job = allow_adult
        .then(|| super::jobs::Job::start_catalog(dir, source_id))
        .transpose()?;
    let installer = SourceInstaller::new(dir);
    let (mut session, bytes, mut context) = {
        let _guard = source_guard();
        if let Access::Interactive(Some(expected)) = access
            && !super::list_sources(dir)
                .map_err(|_| STALE)?
                .contains(expected)
        {
            return Err(STALE.into());
        }
        installer.catalog_session(source_id, Some(expected_sha256), allow_adult)?
    };
    if let Some(job) = &foreground_job {
        context.cancelled = job.0.clone();
    }
    // A linked book is bound to the installation's primary origin. Interactive
    // browsing also supports opaque guest keys and uses the host's HTTP policy.
    if let Access::Linked(expected) | Access::Refresh(_, _, expected) = access {
        // Reinstalling the same module may change its network permissions.
        // Match the exact set and order reviewed by terminal plan + apply.
        if expected.is_some_and(|origins| origins != session.origins()) {
            return Err(STALE.into());
        }
        check_linked_origin(book_key, session.origins())?;
    }
    if let Access::Recovery(selection, job) = access {
        if selection.expected_origins != session.origins()
            || selection.expected_cover_origins != context.policy.cover_origins
        {
            return Err(STALE.into());
        }
        check_linked_origin(book_key, session.origins())?;
        context.cancelled = job.0.clone();
    }
    let module = host().prepare(&bytes).map_err(|_| INVALID)?;
    let digest = module.sha256();
    if digest != expected_sha256 {
        return Err(STALE.into());
    }
    let runtime = if allow_adult {
        super::access::foreground(dir).for_source(source_id)?
    } else {
        host().for_source(source_id)?
    };
    let per_call = context.limits.deadline;
    let mut reading_chapters = false;
    let result = trace_scope::measure(dir, Layer::Source, "source_catalog", || {
        let before = || -> Result<Duration, String> {
            checkpoint()?;
            let _guard = source_guard();
            session.verify(&installer, false)?;
            // Guard contention and revalidation also spend the read budget.
            Ok(per_call.min(remaining()?))
        };
        let mut browsing_cache = None;
        let batch = match access {
            Access::Refresh(db, target, _) => {
                checkpoint()?;
                updates::load(
                    updates::Target {
                        id: target.book_id,
                        revision: target.revision,
                        book_url: book_key,
                        mode: updates::Mode::Manual(db),
                    },
                    &session,
                    &runtime,
                    &bytes,
                    |request| {
                        context.limits.deadline = before()?;
                        // Never advance beyond chapters hidden by a cached
                        // listing from before the provider's watermark.
                        browsing_cache
                            .get_or_insert_with(|| std::mem::take(&mut context.http_cache));
                        context.http_cache.clear();
                        runtime.updates(&bytes, request, &mut context)
                    },
                )
                .map_err(|error| match error.as_str() {
                    "source.verification" => VERIFICATION.into(),
                    "source.permission" | "source.stale" => STALE.into(),
                    "source.invalid" | "source.invalid_response" | "page.incomplete" => {
                        INVALID.into()
                    }
                    "source.limit" => LIMIT.into(),
                    "source.timeout" => "catalog.timeout".into(),
                    "source.cancelled" => "catalog.cancelled".into(),
                    code if code.starts_with("source.") => {
                        execution_error(code, session.origins(), false)
                    }
                    _ => error,
                })?
            }
            _ => updates::Batch::default(),
        };
        if batch
            .checkpoint
            .as_ref()
            .is_some_and(updates::Checkpoint::has_cursor)
        {
            context.http_cache.clear();
        } else if let Some(cache) = browsing_cache.take() {
            // An unsupported callback still uses normal legacy cache rules.
            context.http_cache = cache;
        }
        let execute = |request| {
            context.limits.deadline = before()?;
            reading_chapters = matches!(request, SourceRequest::Chapters { .. });
            let reply = runtime.execute_prepared(&module, &request, &mut context);
            reply.map_err(|error| execution_error(&error, session.origins(), allow_adult))
        };
        let catalog = match batch.changes {
            Some(rows) => fetch_with_changes(book_key, Some(rows), execute)?,
            None => fetch(book_key, execute)?,
        };
        if let Some(cache) = browsing_cache {
            context.http_cache = cache;
        }
        Ok((catalog, batch.checkpoint))
    });
    checkpoint()?;
    // No installation lock is held during guest execution or callbacks. Once
    // revalidated, keep edits, uninstalls and source replacement out of commit.
    let _guard = source_write_guard();
    if context.cancelled.load(std::sync::atomic::Ordering::Acquire) {
        return Err("catalog.cancelled".into());
    }
    remaining()?;
    let current = session.verify(&installer, false).is_ok();
    if current {
        super::health::record(
            dir,
            source_id,
            session.sha256(),
            "source_catalog",
            result.as_ref().err().map(String::as_str),
            started.elapsed(),
        );
    }
    match result {
        Ok((catalog, cursor)) => {
            if matches!(access, Access::Recovery(..)) {
                // A review must not edit the alternate provider's session.
                session.verify(&installer, true)?;
            } else {
                session.finish(&installer, &context)?;
            }
            publish(catalog, cursor, session)
        }
        Err(error) => {
            if error.starts_with(omnira_source_host::webview::WEBVIEW_REQUIRED_MARKER) {
                session.finish(&installer, &context)?;
            } else if current
                && foreground_job.is_some()
                && reading_chapters
                && matches!(
                    error.as_str(),
                    "source.network" | "source.timeout" | "source.rate_limited"
                )
                && can_keep_responses(&installer, source_id, &context)
            {
                // Keep only host-approved GETs for an explicit retry. Never
                // publish a partial catalog, cookies or guest setting changes.
                // finish rechecks the installation and honors concurrent clears.
                let _ = session.finish(&installer, &context);
            }
            Err(error)
        }
    }
}

pub(in crate::data) fn recovery_catalog(
    dir: &str,
    selection: &WasmSourceSelection,
    book_key: &str,
    job: &super::jobs::Job,
) -> Result<(WasmSourceCatalog, CatalogSession), String> {
    with_catalog(
        dir,
        &selection.source_id,
        &selection.expected_sha256,
        book_key,
        Access::Recovery(selection, job),
        &|| job.current().is_err(),
        |catalog, _, session| Ok((catalog, session)),
    )
}

pub fn source_catalog_checked(
    dir: &str,
    source_id: &str,
    expected_sha256: &str,
    book_key: &str,
    allow_adult: bool,
    cancelled: &dyn Fn() -> bool,
) -> Result<WasmSourceCatalog, String> {
    with_catalog(
        dir,
        source_id,
        expected_sha256,
        book_key,
        if allow_adult {
            Access::Interactive(None)
        } else {
            Access::Linked(None)
        },
        cancelled,
        |catalog, _, _| Ok(catalog),
    )
}

/// Server WebView retries must reopen the exact installation observed before
/// the first request. The check and guest snapshot share one short read guard.
pub fn source_catalog_reviewed(
    dir: &str,
    selected: &WasmInstalledSource,
    book_key: &str,
) -> Result<WasmSourceCatalog, String> {
    with_catalog(
        dir,
        &selected.id,
        &selected.sha256,
        book_key,
        Access::Interactive(Some(selected)),
        &|| false,
        |catalog, _, _| Ok(catalog),
    )
}

fn current(
    repo: &mut impl MigrationRepository,
    target: &RefreshTarget,
) -> Result<RefreshTarget, String> {
    migration::refresh_targets(repo, &[target.book_id])
        .map_err(|_| "refresh.storage")?
        .into_iter()
        .find(|row| {
            row.book_id == target.book_id
                && row.revision == target.revision
                && row.source_id == target.source_id
                && row.book_url == target.book_url
        })
        .ok_or_else(|| "refresh.stale".into())
}

pub fn refresh_target(
    db: &str,
    dir: &str,
    target: RefreshTarget,
    expected_sha256: &str,
    cancelled: &dyn Fn() -> bool,
) -> Result<RefreshResult, String> {
    refresh_target_checked(db, dir, target, expected_sha256, None, cancelled)
}

pub(in crate::data) fn refresh_target_checked(
    db: &str,
    dir: &str,
    target: RefreshTarget,
    expected_sha256: &str,
    expected_origins: Option<&[String]>,
    cancelled: &dyn Fn() -> bool,
) -> Result<RefreshResult, String> {
    let mut repo = crate::data::migration::open(db).map_err(|_| "refresh.storage")?;
    current(&mut repo, &target)?;
    with_catalog(
        dir,
        &target.source_id,
        expected_sha256,
        &target.book_url,
        Access::Refresh(db, &target, expected_origins),
        cancelled,
        |catalog, cursor, _| {
            let stored = current(&mut repo, &target)?;
            let info = catalog.info;
            let details = LinkedDetails {
                genres: (!info.genres.is_empty()).then_some(info.genres),
                publication_status: catalog.publication_status,
                source_id: stored.source_id,
                book_url: stored.book_url,
                title: if info.title.is_empty() {
                    stored.title
                } else {
                    info.title
                },
                author: info.author.unwrap_or(stored.author),
                synopsis: info.description.unwrap_or_default(),
                chapters: catalog.chapters,
            };
            if let Some(checkpoint) = cursor {
                return crate::data::migration::save_incremental(db, checkpoint, details);
            }
            migration::refresh_linked_book_counted(
                &mut repo,
                stored.book_id,
                stored.revision,
                details,
            )
        },
    )
}
