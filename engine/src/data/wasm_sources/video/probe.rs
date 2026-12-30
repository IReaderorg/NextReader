//! Opt-in author probe. Use the same installer and revocable playback
//! operations as the app, always in a new disposable profile.
use super::{self as video, DENIED, INVALID, STALE, UNSUPPORTED, WasmSourceSelection, resolver};
use crate::domain::video::{VideoEpisode, VideoQualityPage, VideoResolutionRequest};
use omnira_source_host::{
    http::observe_http_statuses,
    policy::{NetworkPolicy, validate_public_https_url},
    runtime::sha256_hex,
};
use serde_json::{Value, json};
use std::io::Read;

mod extractors;
pub use extractors::ExtractorTap;

pub struct Catalog<'a> {
    pub source: &'a str,
    pub origins: Vec<String>,
}

pub enum Browse<'a> {
    Listing(&'a str),
    Search(&'a str),
}

impl Catalog<'_> {
    pub fn valid(&self) -> bool {
        (1..=32).contains(&self.origins.len())
            && self
                .origins
                .iter()
                .enumerate()
                .all(|(i, o)| public_site(o) && !self.origins[..i].contains(o))
    }

    fn installed(
        &self,
        wasm: &[u8],
        report: &mut Value,
        inspect: impl FnOnce(&str, &WasmSourceSelection, &mut Value) -> Result<(), String>,
    ) -> Result<(), String> {
        if !self.valid() {
            return Err(DENIED.into());
        }
        report["stage"] = json!("install");
        let root = tempfile::tempdir().map_err(|_| "source.storage")?;
        let dir = root.path().to_str().ok_or("source.storage")?;
        let installed = super::super::install_variant(
            dir,
            wasm,
            self.source,
            &sha256_hex(wasm),
            self.origins.clone(),
            Vec::new(),
        )?;
        if installed.id != self.source || installed.nsfw || !installed.enabled {
            return Err(DENIED.into());
        }
        let result = inspect(dir, &WasmSourceSelection::from(&installed), report);
        resolver::clear(dir);
        result
    }

    /// Exercise one real listing or search. Never select a title, request a
    /// stream, or include a query, result identity or URL in the report.
    pub fn browse(
        &self,
        wasm: &[u8],
        operation: Browse<'_>,
        page: u32,
        report: &mut Value,
    ) -> Result<(), String> {
        self.installed(wasm, report, |dir, selected, out| {
            let id = &selected.source_id;
            out["page"] = page.into();
            let (response, statuses) = observe_http_statuses(|| match operation {
                Browse::Listing(listing) => {
                    out["stage"] = json!("listing");
                    super::super::source_book_list(dir, id, listing, page)
                }
                Browse::Search(query) => {
                    out["stage"] = json!("search");
                    super::super::source_search(dir, id, query, page)
                }
            });
            out["catalogHttp"] = json!(statuses);
            let response = response?;
            out["items"] = response.books.len().into();
            out["more"] = response.has_next_page.into();
            out["stage"] = json!("catalogReady");
            Ok(())
        })
    }
}

pub struct Probe<'a> {
    pub catalog: Catalog<'a>,
    pub work: &'a str,
    pub provider: &'a str,
    pub coordinates: Option<(u32, u32)>,
    pub media: Option<&'a str>,
    pub redirects: Vec<&'a str>,
}

fn public_site(origin: &str) -> bool {
    validate_public_https_url(origin)
        .and_then(|u| NetworkPolicy::reviewable_origin(&u))
        .is_ok_and(|o| o == origin)
}

/// Module identities are only for joining back to the local plan. The CLI
/// prints row numbers, never the handle, URL, review token or source IDs.
pub enum ExtractorStage {
    Selection(bool),
    NetworkReview(String),
    Choices { deferred: usize, direct: usize },
    Terminal(String, usize),
}

/// Without an explicit work key only inspect manifests and select a module.
/// Even with a work key, never create an approved lookup or open the media.
pub fn extractor(
    reference: &str,
    work_key: Option<&str>,
    install: impl FnOnce(
        &omnira_source_host::repository::SourceInstaller,
    ) -> Result<omnira_source_host::repository::InstalledWasmSource, String>,
) -> Result<(String, ExtractorStage), String> {
    extractor_path(reference, work_key, &[], install)
}

/// Follow only the author's explicit episode choices. The offline path can
/// name a required review but can never submit its token or start playback.
pub fn extractor_path(
    reference: &str,
    work_key: Option<&str>,
    taps: &[ExtractorTap<'_>],
    install: impl FnOnce(
        &omnira_source_host::repository::SourceInstaller,
    ) -> Result<omnira_source_host::repository::InstalledWasmSource, String>,
) -> Result<(String, ExtractorStage), String> {
    use super::super::{
        map_installed,
        resolution::{Extraction, Grant},
        source_write_guard,
    };
    use omnira_source_host::repository::SourceInstaller;

    let root = tempfile::tempdir().map_err(|_| "source.storage")?;
    let dir = root.path().to_str().ok_or("source.storage")?;
    let row = {
        let _guard = source_write_guard();
        install(&SourceInstaller::new(dir))?
    };
    let catalog = WasmSourceSelection::from(&map_installed(row));
    let mut taps = taps;
    let mut installed_choice = None;
    let (first, network) = {
        let owner = Grant::authority(dir, &catalog)?;
        let selected = match Extraction::registered(&owner, reference) {
            Err(error) if error == "source.conflict" && work_key.is_some() => {
                let (tap, rest) = taps.split_first().ok_or(error)?;
                let (target, _) = omnira_source_host::dependencies::extractor_reference(reference)?;
                let routes = owner.extractor_directory()?;
                let row = routes
                    .candidates(&target)
                    .into_iter()
                    .find(|row| row.id == tap.source && row.approved_origins == tap.origins)
                    .ok_or(DENIED)?;
                taps = rest;
                installed_choice = Some((row.clone(), tap.label));
                Extraction::from_choice(&owner, reference, Some(row))?
            }
            value => value?,
        };
        (selected.grant.source_id, selected.network)
    };
    let Some(key) = work_key else {
        return Ok((first, ExtractorStage::Selection(network)));
    };
    let book = format!("{}/{key}", catalog.expected_origins.first().ok_or(DENIED)?);
    if video::work_key(&book, &catalog.expected_origins)? != key {
        return Err(INVALID.into());
    }
    if taps.len() >= omnira_source_host::dependencies::MAX_EXTRACTORS {
        return Err(INVALID.into());
    }
    let mut choice = extractor_choice(dir, &catalog, key, reference, installed_choice)?;
    for tap in taps {
        let options = video::options(dir, &catalog, &book, &choice, 0)?;
        choice = tap.choose(&options.choices)?.to_owned();
    }
    // A passive lookup in a fresh profile has no cached pages. If it hits
    // that boundary, distinguish a real review from an expired descriptor
    // with the same read-only planner that the player uses.
    let result = match video::select(dir, &catalog, &book, &choice) {
        Ok(asset) => {
            asset.check()?;
            let end = asset
                .extractor
                .as_ref()
                .filter(|g| g.uses_source(&first))
                .ok_or(STALE)?;
            if taps.iter().any(|tap| !end.uses_source(tap.source)) {
                return Err(STALE.into());
            }
            ExtractorStage::Terminal(end.source_id.clone(), asset.subtitles())
        }
        Err(error) if error == video::EXPIRED => {
            let plan = resolver::review(dir, &catalog, &book, &choice)?.ok_or(error)?;
            if taps
                .last()
                .is_some_and(|tap| plan.source_id != tap.source || plan.origins != tap.origins)
            {
                return Err(STALE.into());
            }
            ExtractorStage::NetworkReview(plan.source_id)
        }
        Err(error) if error == STALE => {
            let menu = video::options(dir, &catalog, &book, &choice, 0)?;
            let deferred = menu.choices.iter().filter(|c| c.deferred).count();
            if deferred == 0 {
                return Err(error);
            }
            ExtractorStage::Choices {
                deferred,
                direct: menu.choices.len() - deferred,
            }
        }
        Err(error) => return Err(error),
    };
    Ok((first, result))
}

// Bind the author's exact reference to one real offline catalog track. The
// player rechecks this choice against the active revision before following it.
fn extractor_choice(
    dir: &str,
    catalog: &WasmSourceSelection,
    key: &str,
    reference: &str,
    explicit: Option<(
        omnira_source_host::repository::InstalledWasmSource,
        Option<&str>,
    )>,
) -> Result<String, String> {
    use super::broadcast::Guide;
    use omnira_source_host::{content::Request, runtime::SourceContext};
    let video::book::Snapshot {
        grant: owner,
        wasm,
        features,
        ..
    } = video::book::inspect(dir, catalog, video::book::Area::Video)?.ok_or(STALE)?;
    // Only a plan that named an eligible installed module can descend
    // into a grouped hostname. Preserve ambiguity for plans without a tap.
    let tied = explicit.is_some();
    let (installation, label) = match explicit {
        Some((row, label)) if features.extractor_choices() => (Some(row), label),
        Some(_) => return Err("source.conflict".into()),
        None if features.extractor_choices() => (
            Some(
                owner
                    .extractor_choices(&[reference])?
                    .remove(reference)
                    .ok_or(STALE)?,
            ),
            None,
        ),
        None => (None, None),
    };
    let reply = video::host().for_source(&owner.source_id)?.content(
        &wasm,
        &Request {
            work_key: key.to_owned(),
            ..Default::default()
        },
        &SourceContext::new(owner.policy.clone()),
    )?;
    // Do not infer the requested track from a partial or online catalog.
    if reply.next_cursor.is_some() || omnira_source_host::content::playback_index(&reply.work) {
        return Err(UNSUPPORTED.into());
    }
    let work = &reply.work;
    let mut choice = None;
    for part in &work.parts {
        for segment in &part.segments {
            for track in &segment.tracks {
                if track.deferred_key.as_deref() != Some(reference)
                    || label.is_some_and(|label| track.label != label)
                    || !matches!(track.kind.as_str(), "audio" | "video")
                {
                    continue;
                }
                if choice.is_some() {
                    return Err("source.conflict".into());
                }
                let guide = Guide::read(work, part)?;
                let key_for = |row| {
                    video::content::choice_key(
                        &owner,
                        work,
                        part,
                        segment,
                        track,
                        guide.as_ref(),
                        row,
                    )
                };
                let child = key_for(installation.as_ref())?;
                choice = Some(if tied && video::content::group_extractor_hosts(work) {
                    format!("{}{child}", key_for(None)?)
                } else {
                    child
                });
            }
        }
    }
    choice.ok_or_else(|| STALE.into())
}

impl Probe<'_> {
    /// Reject private configuration before creating a profile or running code.
    pub fn valid(&self) -> bool {
        self.catalog.valid()
            && public_site(self.provider)
            && self.media.is_none_or(public_site)
            && (self.media.is_some() || self.redirects.is_empty())
            && self.redirects.len() <= omnira_source_host::http::DEFAULT_MAX_REDIRECTS
            && self.redirects.iter().enumerate().all(|(i, origin)| {
                public_site(origin)
                    && self.media != Some(*origin)
                    && !self.redirects[..i].contains(origin)
            })
            && !self.work.contains(['?', '#', '\\'])
            && video::work_key(self.work, &self.catalog.origins).is_ok()
    }

    pub fn valid_selection(&self, part: Option<&str>) -> bool {
        part.is_none_or(|key| {
            self.coordinates.is_none()
                && (1..=256).contains(&key.len())
                && key
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_.:".contains(&b))
                && !key.contains("..")
        })
    }

    fn episode<'a>(
        &self,
        episodes: &'a [VideoEpisode],
        part: Option<&str>,
    ) -> Result<&'a VideoEpisode, String> {
        let mut rows = episodes
            .iter()
            .filter(|row| match (part, self.coordinates) {
                (Some(key), None) => row.key == key,
                (None, None) => episodes.len() == 1,
                (None, Some((season, episode))) => {
                    row.season == Some(season) && row.episode == Some(episode)
                }
                _ => false,
            });
        let row = rows.next().ok_or(STALE)?;
        if rows.next().is_some() {
            return Err(STALE.into());
        }
        Ok(row)
    }

    pub fn run(&self, wasm: &[u8], report: &mut Value) -> Result<(), String> {
        self.run_selected(wasm, report, None, None)
    }

    /// Use a stable part key for unnumbered broadcasts. The optional
    /// one-based sidecar uses the player's revocable caption ticket.
    pub fn run_selected(
        &self,
        wasm: &[u8],
        report: &mut Value,
        part: Option<&str>,
        caption: Option<std::num::NonZeroUsize>,
    ) -> Result<(), String> {
        if !self.valid()
            || !self.valid_selection(part)
            || (caption.is_some() && self.media.is_none())
        {
            return Err(DENIED.into());
        }
        self.catalog.installed(wasm, report, |dir, selection, out| {
            self.inspect(
                dir,
                selection,
                out,
                part,
                caption.map(|number| number.get() - 1),
                &[],
            )
        })
    }

    /// Use the real dependency installer in a new profile. Origins for every
    /// selected extractor must be supplied separately from the catalog.
    pub fn run_registered(
        &self,
        report: &mut Value,
        part: Option<&str>,
        caption: Option<std::num::NonZeroUsize>,
        taps: &[ExtractorTap<'_>],
        install: impl FnOnce(
            &omnira_source_host::repository::SourceInstaller,
        )
            -> Result<omnira_source_host::repository::InstalledWasmSource, String>,
    ) -> Result<(), String> {
        use super::super::{map_installed, source_write_guard};
        if !self.valid()
            || !self.valid_selection(part)
            || (caption.is_some() && self.media.is_none())
            || taps.len() >= omnira_source_host::dependencies::MAX_EXTRACTORS
            || taps
                .iter()
                .any(|t| t.origins.is_empty() || t.origins.iter().any(|o| !public_site(o)))
        {
            return Err(DENIED.into());
        }
        let root = tempfile::tempdir().map_err(|_| "source.storage")?;
        let dir = root.path().to_str().ok_or("source.storage")?;
        report["stage"] = json!("install");
        let row = {
            let _guard = source_write_guard();
            install(&omnira_source_host::repository::SourceInstaller::new(dir))?
        };
        if row.id != self.catalog.source
            || row.approved_origins != self.catalog.origins
            || row.nsfw
            || !row.enabled
        {
            return Err(DENIED.into());
        }
        let selection = WasmSourceSelection::from(&map_installed(row));
        let result = self.inspect(
            dir,
            &selection,
            report,
            part,
            caption.map(|n| n.get() - 1),
            taps,
        );
        resolver::clear(dir);
        result
    }

    fn provider_choices(
        &self,
        dir: &str,
        selection: &WasmSourceSelection,
        episode: &VideoEpisode,
        taps: &[ExtractorTap<'_>],
        out: &mut Value,
    ) -> Result<VideoQualityPage, String> {
        let mut candidates = episode
            .choices
            .iter()
            .filter(|c| c.deferred && format!("https://{}", c.host) == self.provider);
        let Some(selected) = candidates.next() else {
            // A direct catalog (e.g. a film with several progressive sizes)
            // has no resolver to call. Never substitute a direct rendition
            // for a requested extractor chain or a failed provider lookup.
            if !taps.is_empty() {
                return Err(UNSUPPORTED.into());
            }
            let choices: Vec<_> = episode
                .choices
                .iter()
                .filter(|row| !row.deferred && format!("https://{}", row.host) == self.provider)
                .cloned()
                .collect();
            if choices.is_empty() {
                return Err(UNSUPPORTED.into());
            }
            out["direct"] = true.into();
            return Ok(VideoQualityPage {
                choices,
                has_next_page: false,
            });
        };
        if candidates.next().is_some() {
            return Err(STALE.into());
        }
        let review = resolver::review(dir, selection, self.work, &selected.id)?.ok_or(DENIED)?;
        if review.source_id != self.catalog.source || review.origins != [self.provider] {
            return Err(DENIED.into());
        }
        out["stage"] = json!("provider");
        let (result, statuses) = observe_http_statuses(|| {
            resolver::fetch(
                dir,
                selection,
                VideoResolutionRequest {
                    book_url: self.work.into(),
                    choice_id: selected.id.clone(),
                    page: 0,
                    token: review.token,
                    operation_id: "probe-lookup".into(),
                },
                true,
            )
        });
        if !statuses.is_empty() {
            out["providerHttp"] = json!(statuses);
            if result.is_err() {
                out["stage"] = if statuses.iter().any(|s| !(200..300).contains(s)) {
                    "providerHttp"
                } else {
                    "providerResponse"
                }
                .into();
            }
        }
        extractors::PlaybackRoute {
            dir,
            catalog: selection,
            book: self.work,
            taps,
        }
        .follow(&selected.id, result, out)
    }

    fn inspect(
        &self,
        dir: &str,
        selection: &WasmSourceSelection,
        out: &mut Value,
        part: Option<&str>,
        caption: Option<usize>,
        taps: &[ExtractorTap<'_>],
    ) -> Result<(), String> {
        out["stage"] = json!("catalog");
        let (episodes, statuses) = observe_http_statuses(|| {
            let plan = resolver::catalog(dir, selection, self.work)?;
            let episodes = if let Some(plan) = plan.review {
                if plan.source_id != self.catalog.source
                    || plan.origins != selection.expected_origins
                {
                    return Err(DENIED.into());
                }
                resolver::fetch_catalog(
                    dir,
                    selection,
                    self.work,
                    &plan.token,
                    "probe-catalog",
                    true,
                )?
            } else {
                plan.episodes
            };
            Ok::<_, String>(episodes)
        });
        out["catalogHttp"] = json!(statuses);
        let episodes = episodes?;
        out["episodes"] = episodes.len().into();
        out["stage"] = json!("identity");
        let episode = self.episode(&episodes, part)?;
        out["servers"] = episode.choices.len().into();
        out["stage"] = json!("originReview");
        let options = self.provider_choices(dir, selection, episode, taps, out)?;
        out["stage"] = json!("descriptors");
        let deferred = options.choices.iter().filter(|c| c.deferred).count();
        out["extractorChoices"] = deferred.into();
        out["qualities"] = (options.choices.len() - deferred).into();
        out["adaptive"] = options
            .choices
            .iter()
            .filter(|row| !row.deferred && row.adaptive)
            .count()
            .into();
        out["captions"] = options
            .choices
            .iter()
            .map(|row| row.subtitles.len())
            .max()
            .unwrap_or_default()
            .into();
        out["more"] = options.has_next_page.into();
        let Some(media) = self.media else {
            return Ok(());
        };
        out["stage"] = json!("mediaReview");
        let choice = options
            .choices
            .iter()
            .find(|row| !row.deferred && format!("https://{}", row.host) == media)
            .ok_or(DENIED)?;
        let asset = video::select(dir, selection, self.work, &choice.id)?;
        if taps
            .iter()
            .any(|tap| !asset.uses_source(dir, Some(tap.source)))
        {
            return Err(STALE.into());
        }
        let url = validate_public_https_url(&asset.choice.url).map_err(|_| DENIED)?;
        if NetworkPolicy::reviewable_origin(&url).as_deref() != Ok(media) {
            return Err(DENIED.into());
        }
        // Route each decision through the same pending-origin review the
        // player uses. A CLI flag cannot add hosts to an installation.
        let mut remaining = self.redirects.clone();
        let mut video_ready = false;
        loop {
            let (result, statuses) = observe_http_statuses(|| {
                if let (true, Some(index)) = (video_ready, caption) {
                    out["stage"] = json!("captionSelection");
                    if index >= asset.subtitles() {
                        return Err("video.caption".into());
                    }
                    out["stage"] = json!("captionTransport");
                    match crate::data::video_playback::remote_subtitles(&asset, index, &|| true) {
                        Ok(cues) => {
                            out["captionCues"] = cues.len().into();
                            Ok(())
                        }
                        Err(error) => {
                            if error == "video.caption" {
                                out["stage"] = json!("captionParse");
                            }
                            Err(error)
                        }
                    }
                } else if let Some(session) =
                    video::AdaptiveSession::new(&asset, "http://127.0.0.1/author")?
                {
                    session.probe(&asset, out)
                } else {
                    out["stage"] = json!("transport");
                    if asset.quality.live {
                        return Err(UNSUPPORTED.into());
                    }
                    asset.open(Some("bytes=0-31"), None).and_then(|mut stream| {
                        stream
                            .body
                            .read_exact(&mut [0u8; 32])
                            .map_err(|_| INVALID.to_owned())
                    })
                }
            });
            // Each approval retries the chain from its original URL. Report
            // the final attempt for each phase, without URLs or response data.
            out[if video_ready {
                "captionHttp"
            } else {
                "mediaHttp"
            }] = json!(statuses);
            if result.is_ok() {
                if !video_ready && caption.is_some() {
                    video_ready = true;
                    out["mediaReady"] = true.into();
                    continue;
                }
                break;
            }
            if result.as_ref().err().map(String::as_str) != Some(DENIED) {
                return result;
            }
            let Some(pending) = asset.pending_redirect()? else {
                return result;
            };
            out["stage"] = json!("redirectReview");
            let Some(index) = remaining.iter().position(|s| *s == pending) else {
                return result;
            };
            asset.decide_redirect(&pending, true)?;
            remaining.swap_remove(index);
            out["approvedRedirects"] = (self.redirects.len() - remaining.len()).into();
        }
        out["stage"] = json!("transportReady");
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unnumbered_broadcast_needs_one_exact_part_key_even_when_titles_match() {
        let probe = Probe {
            catalog: Catalog {
                source: "public.news",
                origins: vec!["https://catalog.example.test".to_owned()],
            },
            work: "https://catalog.example.test/group",
            provider: "https://player.example.test",
            coordinates: None,
            media: None,
            redirects: Vec::new(),
        };
        let episode = |key: &str| VideoEpisode {
            key: key.to_owned(),
            title: "Evening news".into(),
            season: None,
            episode: None,
            broadcast: None,
            choices: Vec::new(),
        };
        let mut items = vec![episode("item-second"), episode("item-first")];
        assert!(probe.episode(&items, None).is_err());
        assert_eq!(
            probe
                .episode(&items, Some("item-first"))
                .expect("one exact part")
                .key,
            "item-first"
        );
        assert!(probe.episode(&items, Some("item-other")).is_err());
        items.push(episode("item-first"));
        assert!(probe.episode(&items, Some("item-first")).is_err());
        for bad in ["", "a/b", "../e", "x?query", "hidden#fragment", "key@name"] {
            assert!(!probe.valid_selection(Some(bad)));
        }
    }
}
