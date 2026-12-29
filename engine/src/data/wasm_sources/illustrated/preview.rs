//! Only the selected page's sanitized image enters the disposable cache.
//! A restored descriptor cannot be resolved as a network track or a download.
use super::{
    IllustratedPage, IllustratedPlan, MAX_PAGES, Page, Session, Source, Track, WasmSourceSelection,
    binding, cache, disk, fetch, id, selected::SelectedReading, sha256_hex,
};
use crate::domain::illustrated::{IllustratedChapter, IllustratedChapterRequest};
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    sync::atomic::AtomicBool,
};

pub(super) fn scope(source: &str) -> String {
    sha256_hex(source.as_bytes())
}

#[derive(Clone)]
pub(super) struct Location {
    pub scope: String,
    pub chapter: String,
}

pub(super) struct Preview {
    location: Location,
    index: Vec<u8>,
    edition: String,
    pub offline: bool,
    pub legacy: bool,
}

// Never persist titles, prose, alt text, source keys, filenames, signed
// locations, per-chapter grants, request headers or account information.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Index {
    chapter: String,
    // Stable page keys describe reading position. Only this additional digest
    // distinguishes replaced image files that reuse those same keys.
    assets: String,
    direction: Option<String>,
    pages: Vec<Leaf>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Leaf {
    key: String,
    width: u32,
    height: u32,
}

fn digest(value: &str) -> bool {
    value.len() == 64 && value.bytes().all(|b| b.is_ascii_hexdigit())
}

impl Index {
    fn decode(bytes: &[u8]) -> Option<Self> {
        let record: Self = serde_json::from_slice(bytes).ok()?;
        let mut seen = HashSet::new();
        if !digest(&record.chapter)
            || !digest(&record.assets)
            || !matches!(
                record.direction.as_deref(),
                None | Some("vertical" | "ltr" | "rtl")
            )
            || !(1..=MAX_PAGES).contains(&record.pages.len())
            || record.pages.iter().any(|page| {
                !digest(&page.key)
                    || !seen.insert(page.key.as_str())
                    || ((page.width, page.height) != (0, 0)
                        && !crate::data::cover::page_dimensions(page.width, page.height))
            })
        {
            return None;
        }
        Some(record)
    }
}

impl Preview {
    pub(super) fn for_plan(
        reading: &SelectedReading,
        chapter: &IllustratedChapter,
        pages: &[IllustratedPage],
        descriptors: &HashMap<String, Page>,
        omitted: bool,
    ) -> Option<Self> {
        let location = reading.location.clone()?;
        // A temporary cache never creates a download recipe. A non-downloadable
        // track needs explicit HTTP freshness on the anonymous image response.
        // Never reconstruct prose from just a subset of its illustrations.
        if omitted
            || pages
                .iter()
                .any(|item| item.before_text.is_some() || item.after_text.is_some())
            || !descriptors.values().any(Self::eligible)
        {
            return None;
        }
        let tracks = pages
            .iter()
            .map(|item| descriptors.get(&item.id).map(|page| &page.track))
            .collect::<Option<Vec<_>>>()?;
        let index = serde_json::to_vec(&Index {
            chapter: chapter.key.clone(),
            assets: id(&("illustrated-assets/v1", tracks)).ok()?,
            direction: chapter.direction.clone(),
            pages: pages
                .iter()
                .map(|p| Leaf {
                    key: p.key.clone(),
                    width: p.width,
                    height: p.height,
                })
                .collect(),
        })
        .ok()?;
        Some(Self {
            location,
            edition: sha256_hex(&index),
            index,
            offline: false,
            legacy: reading.legacy,
        })
    }

    pub(super) fn eligible(page: &Page) -> bool {
        page.track.expires_at.is_none()
            && page.track.deferred_key.is_none()
            && page.review_origin.is_none()
            && page.extractor.is_none()
            && page.track.url.as_deref().is_some_and(|value| {
                // Query strings can be short-lived read tokens. Never derive
                // offline access from a signed or separately reviewed URL.
                !value.contains(['?', '#'])
            })
    }

    // Bind pages to the entire stable edition. Inserting or reordering a
    // page must never splice its old ordinal into a different chapter plan.
    fn page(&self, key: &str) -> String {
        sha256_hex(format!("{}{key}", self.edition).as_bytes())
    }

    pub(super) fn read(&self, dir: &str, key: &str) -> Option<(Vec<u8>, u64)> {
        let stored = disk::read(
            dir,
            &self.location.scope,
            &self.location.chapter,
            &self.page(key),
        )?;
        let (header, image) = stored.split_at_checked(8)?;
        let expires = u64::from_be_bytes(header.try_into().ok()?);
        if fetch::now().ok()? >= expires || !image.starts_with(b"\x89PNG\r\n\x1a\n\0\0\0\rIHDR") {
            return None;
        }
        // Only the bounded, single-frame raster produced by reader_preview is
        // eligible. Check dimensions before a disk value reaches a UI decoder.
        let width = u32::from_be_bytes(image.get(16..20)?.try_into().ok()?);
        let height = u32::from_be_bytes(image.get(20..24)?.try_into().ok()?);
        if !crate::data::cover::page_dimensions(width, height) {
            return None;
        }
        Some((image.to_vec(), expires))
    }

    pub(super) fn save(
        &self,
        dir: &str,
        key: &str,
        png: &[u8],
        expires: u64,
        cancelled: &AtomicBool,
    ) {
        if self.offline || cancelled.load(std::sync::atomic::Ordering::Acquire) {
            return;
        }
        let Ok(now) = fetch::now() else { return };
        if expires <= now || expires - now > super::freshness::MAX_TTL as u64 {
            return;
        }
        let mut bytes = Vec::with_capacity(png.len() + 8);
        bytes.extend_from_slice(&expires.to_be_bytes());
        bytes.extend_from_slice(png);
        disk::save(
            dir,
            &self.location.scope,
            &self.location.chapter,
            &self.page(key),
            &self.index,
            &bytes,
            cancelled,
        );
    }
}

pub(super) fn reopen(
    dir: &str,
    selection: &WasmSourceSelection,
    request: &IllustratedChapterRequest,
    source: Source,
    slot: &cache::Metadata,
) -> Result<Option<IllustratedPlan>, String> {
    let Some(reading) = slot.reading.as_ref() else {
        return Ok(None);
    };
    let Some(location) = reading.location.clone() else {
        return Ok(None);
    };
    let Some(index) = disk::load_index(dir, &location.scope, &location.chapter) else {
        return Ok(None);
    };
    let Some(record) = Index::decode(&index) else {
        return Ok(None);
    };
    let chapter = IllustratedChapter {
        title: request.chapter_title.clone(),
        key: record.chapter,
        direction: record.direction,
    };
    let binding = binding(dir, selection, &request.book_url, &chapter.key)?;
    let mut nonce = [0u8; 16];
    getrandom::fill(&mut nonce).map_err(|_| super::STALE)?;
    let mut pages = Vec::with_capacity(record.pages.len());
    let mut descriptors = HashMap::with_capacity(record.pages.len());
    for (ordinal, leaf) in record.pages.into_iter().enumerate() {
        let page_id = id(&("illustrated-local/v1", &binding, nonce, &leaf.key))?;
        descriptors.insert(
            page_id.clone(),
            Page {
                key: leaf.key.clone(),
                ordinal: ordinal as u32,
                segment: String::new(),
                track: Track::default(),
                review_origin: None,
                extractor: None,
            },
        );
        pages.push(IllustratedPage {
            id: page_id,
            key: leaf.key,
            width: leaf.width,
            height: leaf.height,
            before_text: None,
            after_text: None,
            alt: None,
        });
    }
    let origins = super::index::allowed(&source)?;
    source.grant.current()?;
    cache::remember(
        Session {
            binding,
            chapter_title: chapter.title.clone(),
            next_title: None,
            grant: source.grant,
            work: source.work,
            part: String::new(),
            index_hint: None,
            pages: descriptors,
            download: None,
            origins: origins.clone(),
            extractors: HashMap::new(),
            cancelled: Default::default(),
            reads: Default::default(),
            images: Default::default(),
            linked: reading.link.clone(),
            can_save: reading.can_save,
            vertical: chapter.direction.as_deref() == Some("vertical"),
            preview: Some(Preview {
                location,
                edition: sha256_hex(&index),
                index,
                offline: true,
                legacy: false,
            }),
        },
        slot,
    )?;
    Ok(Some(IllustratedPlan {
        chapter,
        pages,
        origins,
        download: None,
        text_omitted: None,
    }))
}
