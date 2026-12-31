//! Open exactly the reviewed chapter. Neither catalog ordering nor the text
//! printed next to a chapter is an identity.
use super::super::{
    access, check_linked_origin, jobs::Job, resolution::book, saved::visits,
    source_chapter_content_checked,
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

pub(super) struct LinkPosition {
    pub revision: String,
    pub visit: Option<visits::ReviewedVisit>,
}

#[derive(Clone)]
pub(super) struct Link {
    pub book_id: u32,
    pub ordinal: u32,
    revision: u32,
    chapter_digest: String,
    pub position: Arc<Mutex<LinkPosition>>,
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
    pub writer: Writer,
    pub location: Option<preview::Location>,
    pub legacy: bool,
}

// Whole-work plans resolve their owner separately. A selected chapter is
// bound to the precise ledger and row seen when the source was reviewed.
#[derive(Clone, Copy)]
pub(super) enum Writer {
    Catalog,
    Disabled,
    Linked,
    Saved(u32),
    Visit([u8; 32]),
}

impl Writer {
    pub(super) fn check(self, media: bool, id: u32) -> Result<(), String> {
        match self {
            Self::Disabled | Self::Visit(_) => Err(DENIED.into()),
            Self::Saved(expected) if !media || expected != id => Err(STALE.into()),
            Self::Linked if media => Err(STALE.into()),
            _ => Ok(()),
        }
    }
}

fn linked(
    db: &str,
    source: &str,
    request: &IllustratedChapterRequest,
) -> Result<(Option<Link>, Option<IllustratedProgress>), String> {
    let (book_id, ordinal, revision) =
        match (request.book_id, request.ordinal, request.link_revision) {
            (None, None, None) => {
                if request.private_reading
                    || request.adult_consent
                    || !super::super::saved::public_work(&request.book_url)
                    || !std::path::Path::new(db).is_file()
                {
                    return Ok((None, None));
                }
                let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
                let tx = library.connection().transaction().map_err(|_| STORAGE)?;
                let state =
                    progress::owner(&progress::MEDIA, &tx, source, &request.book_url, None)?
                        .map(|id| {
                            let work = linked_digest(source, &request.book_url);
                            progress::positions_in(&progress::MEDIA, &tx, id, &work)
                        })
                        .transpose()?;
                return Ok((None, state));
            }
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
        position: Arc::new(Mutex::new(LinkPosition {
            revision: position.revision,
            visit: None,
        })),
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
pub(in crate::data::wasm_sources) fn chapter_part_key(
    chapter_url: &str,
    work: &str,
    origins: &[String],
) -> Option<String> {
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
    #[cfg(test)]
    check_linked_origin(&request.chapter_url, &source.grant.policy.approved_origins)
        .map_err(|_| DENIED)?;
    #[cfg(not(test))]
    let _ = check_linked_origin;
    let normalized_chapter =
        super::normalize_image_url(&request.chapter_url, source.grant.policy.allow_loopback);
    validate_public_https_url(&normalized_chapter).map_err(|_| DENIED)?;
    let (link, mut progress) = linked(db, &source.grant.source_id, request)?;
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
        writer: match (&link, &progress) {
            (None, None)
                if !request.private_reading
                    && !request.adult_consent
                    && visits::public_chapter(&request.book_url, &request.chapter_url) =>
            {
                Writer::Visit(linked_digest(&selection.source_id, &request.chapter_url))
            }
            (_, None) => Writer::Disabled,
            (Some(_), _) => Writer::Linked,
            (None, Some(state)) => Writer::Saved(state.book_id),
        },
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
            if let Some(reading) = &slot.reading
                && (reading.link.is_some() || matches!(reading.writer, Writer::Saved(_)))
            {
                let mut library = SqliteLibrary::open_existing(db).map_err(|_| STORAGE)?;
                let tx = library.connection().transaction().map_err(|_| STORAGE)?;
                if let Some(link) = &reading.link {
                    link.current(&tx)?;
                    if !request.private_reading
                        && !request.adult_consent
                        && let Some(state) = progress.as_mut()
                    {
                        let visit = visits::review_link(
                            &tx,
                            &selection.source_id,
                            &request.book_url,
                            &request.chapter_url,
                            active,
                            state,
                        )?;
                        // The cached plan shares this lock with its writer.
                        // Release the SQLite snapshot before taking it.
                        drop(tx);
                        link.position.lock().map_err(|_| STALE)?.visit = visit;
                    }
                } else if let Writer::Saved(id) = reading.writer {
                    progress::owner(
                        &progress::MEDIA,
                        &tx,
                        &selection.source_id,
                        &request.book_url,
                        Some(id),
                    )?
                    .ok_or(STALE)?;
                }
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
    use super::{
        IllustratedChapterRequest, SqliteLibrary, chapter_part_key, linked, linked_digest,
    };
    use crate::data::{sqlite::evict_path, wasm_sources::saved::insert_in};

    #[test]
    fn selected_chapter_resumes_only_explicitly_saved_public_media() {
        let dir = tempfile::tempdir().expect("temporary illustrated library");
        let path = dir.path().join("library.sqlite");
        let db = path.to_str().expect("UTF-8 database path");
        let source = "example.library";
        let mut request = IllustratedChapterRequest {
            book_url: "https://works.example.org/library/one".into(),
            chapter_url: "https://works.example.org/library/one/chapter/2".into(),
            chapter_title: "Two".into(),
            book_id: None,
            link_revision: None,
            ordinal: None,
            operation_id: String::new(),
            approved_origins: vec![],
            consent: false,
            adult_consent: false,
            private_reading: false,
        };
        assert!(
            linked(db, source, &request)
                .expect("check the unsaved chapter")
                .1
                .is_none()
        );
        let mut library = SqliteLibrary::open(db).expect("open the test library");
        let conn = library.connection();
        let id =
            insert_in(conn, source, &request.book_url, "Coast", "manhwa").expect("save the manhwa");
        let work = linked_digest(source, &request.book_url);
        conn.execute(
            "INSERT INTO media_illustrated_positions VALUES(?1,?2,'',?3,?4,6,750000,2)",
            rusqlite::params![id, &work[..], "a".repeat(64), "b".repeat(64)],
        )
        .expect("seed the saved page and offset");
        drop(library);
        evict_path(db);
        let (link, state) = linked(db, source, &request).expect("match by source and work");
        assert!(link.is_none());
        let state = state.expect("a saved chapter must have state");
        assert_eq!((state.book_id, state.revision), (id, 2));
        let writer = super::Writer::Saved(id);
        assert!(writer.check(true, id).is_ok());
        assert!(writer.check(false, id).is_err());
        assert!(writer.check(true, id + 1).is_err());
        assert!(super::Writer::Disabled.check(true, id).is_err());
        let visitor = super::Writer::Visit(linked_digest(source, &request.chapter_url));
        assert!(visitor.check(true, id).is_err());
        assert!(visitor.check(false, id).is_err());
        let resume = state.resume.expect("restore the matched page");
        assert_eq!((resume.page, resume.offset), (6, 750000));
        assert!(
            linked(db, "example.other", &request)
                .expect("check a different source")
                .1
                .is_none()
        );
        request.private_reading = true;
        assert!(
            linked(db, source, &request)
                .expect("exclude a private reading session")
                .1
                .is_none()
        );
        request.private_reading = false;
        request.adult_consent = true;
        assert!(
            linked(db, source, &request)
                .expect("exclude an adult reading session")
                .1
                .is_none()
        );
        evict_path(db);
    }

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
