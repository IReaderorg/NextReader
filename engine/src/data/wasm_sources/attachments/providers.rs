//! Optional subtitle searches are bound to one playback ticket and service.
//! Keep the raw links in memory, separate from the offline export catalog.
use super::{
    Asset, AttachmentCatalog, AttachmentItem, CaptionScope, DENIED, Grant, Job, MAX_FILE,
    MAX_ITEMS, Part, Purpose, Request, STALE, Segment, Track, files, hash, public_label,
};
use crate::domain::video::VideoCue;
use omnira_source_sdk::content::subtitles;
use std::collections::HashSet;
use std::sync::{Arc, Mutex};

pub(in crate::data::wasm_sources) fn subtitle_handles(part: &Part) -> Vec<String> {
    let Some(meta) = part
        .metadata
        .get(subtitles::METADATA)
        .filter(|m| m.version == 1)
    else {
        return Vec::new();
    };
    (1..=2)
        .filter_map(|slot| {
            let target = meta.values.get(&format!("slot{slot}"))?;
            match (part.kind.as_str(), target.split_once('.')?.0) {
                ("episode", "series" | "anime") | ("movie", "movie" | "anime") => {
                    subtitles::handle(slot, target).ok()
                }
                _ => None,
            }
        })
        .collect()
}

#[derive(Clone)]
pub(super) struct Provider {
    item: AttachmentItem,
    handle: String,
    grant: Arc<Grant>,
    results: Arc<Mutex<Vec<(AttachmentItem, Track)>>>,
}

fn available(track: &Track) -> bool {
    track.expires_at.is_none_or(|until| {
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .is_ok_and(|now| now.as_secs() < until)
    })
}

fn merge_searches(
    mut catalog: AttachmentCatalog,
    mut actions: Vec<AttachmentItem>,
    mut matches: Vec<(usize, AttachmentItem)>,
) -> AttachmentCatalog {
    actions.append(&mut catalog.items);
    if actions.len() + matches.len() > MAX_ITEMS {
        // Keep search actions and local tracks first. Share remaining rows
        // across services in slot order, retaining each service's ranking.
        matches.sort_by_key(|(rank, _)| *rank);
        catalog.truncated = true;
    }
    actions.extend(matches.into_iter().map(|(_, item)| item));
    actions.truncate(MAX_ITEMS);
    catalog.items = actions;
    catalog
}

impl CaptionScope {
    pub(in crate::data::wasm_sources) fn attach_providers(
        &mut self,
        owner: &Grant,
        handles: Vec<String>,
    ) {
        for handle in handles {
            let Ok(Some(grant)) = owner.playback_service(&handle, None) else {
                continue;
            };
            let origins = grant.policy.approved_origins.clone();
            let Some(domain) = origins.first().and_then(|s| s.strip_prefix("https://")) else {
                continue;
            };
            let Ok(id) = hash(&("service-subtitles/v1", &handle, &grant.revision, &origins)) else {
                continue;
            };
            self.providers.push(Provider {
                item: AttachmentItem {
                    id: format!("provider.{id}"),
                    kind: "subtitle_provider".into(),
                    title: domain.to_owned(),
                    extension: String::new(),
                    library_format: None,
                    language: None,
                    size: 0,
                    extractor: None,
                    additional_extractors: None,
                    origins,
                },
                handle,
                grant: Arc::new(grant),
                results: Default::default(),
            });
        }
    }

    pub(super) fn with_providers(
        &self,
        catalog: Result<AttachmentCatalog, String>,
        job: &Job,
    ) -> Result<AttachmentCatalog, String> {
        job.current()?;
        if self.providers.is_empty() {
            return catalog;
        }
        let catalog = catalog.unwrap_or_else(|_| AttachmentCatalog {
            items: vec![],
            truncated: true,
        });
        let mut actions = Vec::new();
        let mut matches = Vec::new();
        for provider in &self.providers {
            provider.grant.current()?;
            actions.push(provider.item.clone());
            matches.extend(
                provider
                    .results
                    .lock()
                    .map_err(|_| STALE)?
                    .iter()
                    .filter(|(_, track)| available(track))
                    .enumerate()
                    .map(|(rank, (item, _))| (rank, item.clone())),
            );
        }
        Ok(merge_searches(catalog, actions, matches))
    }

    pub(in crate::data) fn discover(
        &self,
        dir: &str,
        id: &str,
        origins: &[String],
        job: &Job,
    ) -> Result<AttachmentCatalog, String> {
        let provider = self
            .providers
            .iter()
            .find(|p| p.item.id == id && p.item.origins == origins)
            .ok_or(DENIED)?;
        job.current()?;
        let source = self.source(dir)?;
        let grant = &provider.grant;
        grant.current()?;
        let request = Request {
            work_key: provider.handle.clone(),
            ..Request::default()
        };
        let page = grant.selected_page(&source.wasm, &request, Arc::clone(&job.0))?;
        let part = page.work.parts.first().ok_or(STALE)?;
        let segment = part.segments.first().ok_or(STALE)?;
        let mut seen = HashSet::new();
        let mut matches = Vec::new();
        for track in &segment.tracks {
            if !available(track)
                || !public_label(&track.label)
                || track.size.is_some_and(|n| n > MAX_FILE as u64)
            {
                continue;
            }
            let asset = Asset::Track(part, segment, track);
            let Ok(mut item) = asset.describe(&source, grant, Purpose::Playback(self)) else {
                continue;
            };
            if !seen.insert((&track.url, &track.language)) {
                continue;
            }
            item.id = format!("sub.{}", hash(&(id, &item.id))?);
            item.extractor = Some(provider.item.title.clone());
            matches.push((item, track.clone()));
        }
        if matches.is_empty() {
            return Err("source.unavailable".into());
        }
        let items = matches.iter().map(|(item, _)| item.clone()).collect();
        grant.current()?;
        job.current()?;
        *provider.results.lock().map_err(|_| STALE)? = matches;
        Ok(AttachmentCatalog {
            items,
            truncated: false,
        })
    }

    pub(super) fn read_provider(
        &self,
        dir: &str,
        id: &str,
        origins: &[String],
        job: &Job,
    ) -> Result<Vec<VideoCue>, String> {
        for provider in &self.providers {
            let selected = provider
                .results
                .lock()
                .map_err(|_| STALE)?
                .iter()
                .find(|(item, _)| item.id == id)
                .cloned();
            let Some((item, track)) = selected else {
                continue;
            };
            if item.origins != origins {
                return Err(DENIED.into());
            }
            let source = self.source(dir)?;
            provider.grant.current()?;
            let segment = Segment {
                kind: "subtitle".into(),
                ..Default::default()
            };
            let asset = Asset::Track(&Part::default(), &segment, &track);
            let cues = files::play(&source, &item, asset, &provider.grant, job, self)?;
            provider.grant.current()?;
            return Ok(cues);
        }
        Err(STALE.into())
    }
}

#[test]
fn caption_overflow_preserves_actions_local_tracks_and_each_service_order() {
    let item = |id: &str| AttachmentItem {
        id: id.into(),
        kind: "subtitle".into(),
        title: id.into(),
        extension: "vtt".into(),
        library_format: None,
        language: None,
        size: 0,
        extractor: None,
        additional_extractors: None,
        origins: Vec::new(),
    };
    let catalog = AttachmentCatalog {
        items: vec![item("local")],
        truncated: false,
    };
    let actions = vec![item("search-a"), item("search-b")];
    let mut matches = Vec::new();
    for slot in ["a", "b"] {
        for rank in 0..64 {
            matches.push((rank, item(&format!("{slot}-{rank}"))));
        }
    }
    let page = merge_searches(catalog, actions, matches);
    assert!(page.truncated);
    assert_eq!(page.items.len(), MAX_ITEMS);
    let ids: Vec<_> = page.items.iter().map(|entry| entry.id.as_str()).collect();
    assert_eq!(&ids[..3], ["search-a", "search-b", "local"]);
    assert_eq!(&ids[3..7], ["a-0", "b-0", "a-1", "b-1"]);
    assert_eq!(&ids[MAX_ITEMS - 2..], ["b-61", "a-62"]);
}

#[test]
fn only_unexpired_service_tracks_remain_eligible_after_refresh() {
    assert!(available(&Track::default()));
    assert!(!available(&Track {
        expires_at: Some(0),
        ..Default::default()
    }));
    assert!(available(&Track {
        expires_at: Some(u64::MAX),
        ..Default::default()
    }));
}
