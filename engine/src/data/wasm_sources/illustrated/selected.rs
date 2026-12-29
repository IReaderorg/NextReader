//! Open exactly the reviewed chapter. Neither catalog ordering nor the text
//! printed next to a chapter is an identity.
use super::super::{
    access, check_linked_origin, jobs::Job, resolution::book, source_chapter_content_checked,
};
use super::{
    DENIED, INVALID, LIMIT, MAX_ORIGINS, Part, Request, STALE, Source, UNSUPPORTED,
    WasmSourceSelection, binding, cache, check_selection, describe, id, index, legacy, preview,
    progress, sha256_hex, validate_public_https_url, work_key,
};
use crate::{
    data::{linked::linked_digest, sqlite::SqliteLibrary},
    domain::illustrated::{
        IllustratedChapterOpen, IllustratedChapterRequest, IllustratedPlan, IllustratedProgress,
    },
};
use omnira_source_host::repository::SourceFeatures;
use rusqlite::{Connection, OptionalExtension, params};
use std::sync::{Arc, Mutex};

const STORAGE: &str = "source.unavailable";

#[derive(Clone)]
pub(super) struct Link {
    pub book_id: u32,
    pub ordinal: u32,
    revision: u32,
    chapter_digest: String,
    pub position: Arc<Mutex<String>>,
}

impl Link {
    pub(super) fn current(&self, db: &Connection) -> Result<(), String> {
        let linked = crate::data::linked::linked_chapter_window(db, self.book_id, &[self.ordinal])?
            .ok_or(STALE)?;
        if linked.revision != self.revision
            || linked.ordinals.as_slice() != [self.ordinal]
            || linked
                .chapters
                .first()
                .is_none_or(|row| sha256_hex(row.url.as_bytes()) != self.chapter_digest)
        {
            return Err(STALE.into());
        }
        Ok(())
    }
}

pub(super) struct SelectedReading {
    pub link: Option<Link>,
    pub can_save: bool,
    pub location: Option<preview::Location>,
    pub legacy: bool,
}

fn linked(
    db: &str,
    source: &str,
    request: &IllustratedChapterRequest,
) -> Result<(Option<Link>, Option<IllustratedProgress>), String> {
    let (book_id, ordinal, revision) =
        match (request.book_id, request.ordinal, request.link_revision) {
            (None, None, None) => return Ok((None, None)),
            (Some(book), Some(ordinal), Some(revision)) => (book, ordinal, revision),
            _ => return Err(INVALID.into()),
        };
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
    let tx = library.connection().transaction().map_err(|_| STORAGE)?;
    tx.query_row(
        "SELECT 1 FROM linked_books
             WHERE book_id=?1 AND source_id=?2 AND book_url=?3",
        params![book_id, source, request.book_url],
        |_| Ok(()),
    )
    .optional()
    .map_err(|_| STORAGE)?
    .ok_or(STALE)?;
    let position = crate::data::reading::position::current(&tx, book_id).map_err(|_| STALE)?;
    let link = Link {
        book_id,
        ordinal,
        revision,
        chapter_digest: sha256_hex(request.chapter_url.as_bytes()),
        position: Arc::new(Mutex::new(position.revision)),
    };
    link.current(&tx)?;
    let progress = if request.private_reading {
        None
    } else {
        let work = linked_digest(source, &request.book_url);
        Some(progress::positions_in(
            &progress::LINKED,
            &tx,
            book_id,
            &work,
        )?)
    };
    Ok((Some(link), progress))
}

/// A page list can use multiple cursors, but each must refer to the
/// requested chapter. Never issue an unselected full-title lookup here.
fn resolve(
    source: &Source,
    lookup: &index::Lookup<'_>,
    key: &str,
) -> Result<(String, Part), String> {
    let mut query = Request {
        work_key: source.work.clone(),
        part_key: Some(key.to_owned()),
        ..Default::default()
    };
    let mut selected: Option<(String, Part)> = None;
    let mut seen = std::collections::HashSet::new();
    let mut budget = 2 * 1024 * 1024usize;
    loop {
        let response = lookup.page(source, &query)?;
        let mut parts = response.work.parts.into_iter();
        let mut part = parts.next().ok_or(STALE)?;
        if parts.next().is_some()
            || part.key != key
            || part.segments.is_empty()
            || !matches!(
                part.kind.as_str(),
                "chapter" | "special" | "episode" | "volume"
            )
            || part
                .segments
                .iter()
                .any(|s| !matches!(s.kind.as_str(), "image" | "text"))
        {
            return Err(INVALID.into());
        }
        budget = budget
            .checked_sub(serde_json::to_vec(&part).map_err(|_| INVALID)?.len())
            .ok_or(LIMIT)?;
        if let Some((_, first)) = &mut selected {
            if first.kind != part.kind
                || first.direction != part.direction
                || first.language != part.language
            {
                return Err(STALE.into());
            }
            first.segments.append(&mut part.segments);
        } else {
            selected = Some((response.work.title, part));
        }
        let Some(cursor) = response.next_cursor else {
            return selected.ok_or(STALE.into());
        };
        if !seen.insert(cursor.clone()) {
            return Err(INVALID.into());
        }
        query.cursor = Some(cursor);
    }
}

struct Target<'a> {
    dir: &'a str,
    selection: &'a WasmSourceSelection,
    request: &'a IllustratedChapterRequest,
    job: &'a Job,
}

/// Strip only a redundant `?work=<book>` parent marker matching this exact
/// book. Any other query or fragment stays opaque so distinct legacy chapter
/// identities never collapse onto one bare path.
fn chapter_part_key(chapter_url: &str, work: &str, origins: &[String]) -> Option<String> {
    if chapter_url.contains('#') {
        return None;
    }
    let base = match chapter_url.split_once('?') {
        None => chapter_url,
        Some((path, query)) if query.strip_prefix("work=") == Some(work) => path,
        Some(_) => return None,
    };
    work_key(base, origins).ok()
}

impl Target<'_> {
    fn describe(
        &self,
        source: Source,
        slot: &mut cache::Metadata,
        has_content: bool,
    ) -> Result<IllustratedPlan, String> {
        let request = self.request;
        let chapter_url = request.chapter_url.as_str();
        let key = chapter_part_key(
            chapter_url,
            &source.work,
            &source.grant.policy.approved_origins,
        );
        let mut found = None;
        let mut kind = None;
        if has_content && let Some(key) = key.as_deref() {
            kind = source.chapters(slot, |title, chapter, part, next| {
                if part.key != key {
                    return Ok(false);
                }
                found = Some((title.to_owned(), chapter, part, next.map(str::to_owned)));
                Ok(true)
            })?;
        }
        let lookup = kind.as_deref().map(|k| index::Lookup::new(self.job, k));
        let selected = if let Some(active) = lookup.as_ref() {
            let (title, part) = resolve(&source, active, key.as_deref().ok_or(STALE)?)?;
            if !source.metadata_only && part.segments.iter().all(|item| item.kind == "text") {
                return Err("source.text_chapter".into());
            }
            (title, source.chapter(&part)?, part, None)
        } else if let Some(selected) = found {
            selected
        } else {
            if source.metadata_only {
                return Err(UNSUPPORTED.into());
            }
            // ABI 1 provides an ordered list of text and image references.
            // Stop at that list. The page viewer owns all image requests.
            self.job.current()?;
            source.grant.current()?;
            let pages = source_chapter_content_checked(
                &access::foreground(self.dir),
                self.dir,
                &source.grant.source_id,
                chapter_url,
                Some(Arc::clone(&self.job.0)),
                || self.job.current().is_ok(),
            )?;
            self.job.current()?;
            source.grant.current()?;
            let key = key.unwrap_or_else(|| sha256_hex(chapter_url.as_bytes()));
            let part = legacy::part(pages, key, request.chapter_title.clone())?;
            if let Some(reading) = slot.reading.as_mut() {
                reading.legacy = true;
            }
            (part.title.clone(), source.chapter(&part)?, part, None)
        };
        let owner = binding(self.dir, self.selection, &request.book_url, &selected.1.key)?;
        describe(
            self.dir,
            &request.book_url,
            owner,
            source,
            selected,
            slot,
            lookup.as_ref(),
        )
    }
}

pub fn open(
    db: &str,
    dir: &str,
    selection: &WasmSourceSelection,
    request: &IllustratedChapterRequest,
) -> Result<IllustratedChapterOpen, String> {
    check_selection(selection, &request.book_url)?;
    if request.chapter_url.len() > 4096
        || request.chapter_title.len() > 4096
        || request.approved_origins.len() > MAX_ORIGINS
        || request
            .approved_origins
            .iter()
            .any(|origin| origin.len() > 4096)
    {
        return Err(LIMIT.into());
    }
    let job = Job::start(dir, selection, &request.operation_id)?;
    let mut slot = cache::Metadata::start(dir, &selection.source_id, Arc::clone(&job.0))?;
    let snapshot = book::inspect_reader(dir, selection, request.adult_consent)?;
    let features = SourceFeatures::from_review(&snapshot.review, &snapshot.features);
    if features.extractor_only {
        return Err(DENIED.into());
    }
    let source = Source::from_snapshot(snapshot, &request.book_url)?;
    check_linked_origin(&request.chapter_url, &source.grant.policy.approved_origins)
        .map_err(|_| DENIED)?;
    validate_public_https_url(&request.chapter_url).map_err(|_| DENIED)?;
    let (link, progress) = linked(db, &source.grant.source_id, request)?;
    let location = if request.private_reading || request.adult_consent {
        None
    } else {
        Some(preview::Location {
            scope: preview::scope(&source.grant.source_id),
            chapter: id(&(
                "illustrated-preview/v1",
                &source.grant.revision,
                selection,
                &request.book_url,
                &request.chapter_url,
            ))?,
        })
    };
    slot.reading = Some(SelectedReading {
        // Even private readers must revalidate the current link after resolving
        // a chapter. A valid link by itself cannot authorize a progress write.
        can_save: !request.private_reading && link.is_some(),
        link,
        location,
        legacy: false,
    });
    job.current()?;
    let plan = if request.consent {
        let target = Target {
            dir,
            selection,
            request,
            job: &job,
        };
        Some(target.describe(source, &mut slot, features.content)?)
    } else {
        preview::reopen(dir, selection, request, source, &slot)?
    };
    if let Some(active) = &plan {
        let result = job.current().and_then(|()| {
            if let Some(link) = slot.reading.as_ref().and_then(|r| r.link.as_ref()) {
                let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
                let tx = library.connection().transaction().map_err(|_| STORAGE)?;
                link.current(&tx)?;
            }
            slot.current()
        });
        if let Err(error) = result {
            if let Some(first) = active.pages.first() {
                let _ = super::close(
                    dir,
                    selection,
                    &request.book_url,
                    &active.chapter.key,
                    &first.id,
                );
            }
            return Err(error);
        }
    }
    Ok(IllustratedChapterOpen {
        cached: plan.is_some() && !request.consent,
        plan,
        progress,
    })
}

#[cfg(test)]
mod tests {
    use super::chapter_part_key;

    #[test]
    fn chapter_part_key_strips_only_matching_parent_work_marker() {
        let origins = vec!["https://asurascans.com".to_owned()];
        let work = "series/damn-reincarnation";

        assert_eq!(
            chapter_part_key(
                "https://asurascans.com/series/damn-reincarnation/chapter/1",
                work,
                &origins,
            )
            .as_deref(),
            Some("series/damn-reincarnation/chapter/1"),
        );
        assert_eq!(
            chapter_part_key(
                "https://asurascans.com/series/damn-reincarnation/chapter/1?work=series/damn-reincarnation",
                work,
                &origins,
            )
            .as_deref(),
            Some("series/damn-reincarnation/chapter/1"),
        );
        assert_eq!(
            chapter_part_key(
                "https://asurascans.com/series/damn-reincarnation/chapter/1?work=series/other",
                work,
                &origins,
            ),
            None,
        );
        assert_eq!(
            chapter_part_key(
                "https://asurascans.com/series/damn-reincarnation/chapter/1?id=1",
                work,
                &origins,
            ),
            None,
        );
        assert_eq!(
            chapter_part_key(
                "https://asurascans.com/series/damn-reincarnation/chapter/1?work=series/damn-reincarnation&page=2",
                work,
                &origins,
            ),
            None,
        );
        assert_eq!(
            chapter_part_key(
                "https://asurascans.com/series/damn-reincarnation/chapter/1?work=series/damn-reincarnation#top",
                work,
                &origins,
            ),
            None,
        );
    }
}
