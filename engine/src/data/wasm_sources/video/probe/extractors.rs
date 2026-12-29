//! Author-only taps on exactly one displayed extractor. Matching a module
//! in a local plan cannot by itself approve a network call.
use super::{DENIED, INVALID, WasmSourceSelection, resolver, video};
use crate::domain::video::{VideoQuality, VideoQualityPage, VideoResolutionRequest};
use omnira_source_host::{dependencies::MAX_EXTRACTORS, http::observe_http_statuses};
use serde_json::{Value, json};

pub struct ExtractorTap<'a> {
    pub source: &'a str,
    pub origins: &'a [String],
    pub label: Option<&'a str>,
}

impl ExtractorTap<'_> {
    pub(super) fn choose<'a>(&self, choices: &'a [VideoQuality]) -> Result<&'a str, String> {
        let mut matching = choices.iter().filter(|item| {
            item.deferred
                && self
                    .origins
                    .iter()
                    .any(|origin| origin.strip_prefix("https://") == Some(item.host.as_str()))
                && self.label.is_none_or(|label| item.label == label)
        });
        let first = matching.next().ok_or("source.selection_required")?;
        if let Some(second) = matching.next() {
            // A negotiated hostname tie exposes the installed module IDs.
            // The engine still binds the choice to the module and verifies
            // its identity again before a review or network operation.
            let mut exact = [first, second]
                .into_iter()
                .chain(matching)
                .filter(|item| item.server.as_deref() == Some(self.source));
            let choice = exact.next().ok_or("source.conflict")?;
            if exact.next().is_some() {
                return Err("source.conflict".into());
            }
            return Ok(&choice.id);
        }
        Ok(&first.id)
    }
}

pub(super) struct PlaybackRoute<'a> {
    pub dir: &'a str,
    pub catalog: &'a WasmSourceSelection,
    pub book: &'a str,
    pub taps: &'a [ExtractorTap<'a>],
}

impl PlaybackRoute<'_> {
    /// A single legacy handoff can require a second plan for the same
    /// selection. A menu always requires a new explicitly addressed child.
    pub(super) fn follow(
        &self,
        root: &str,
        mut page: Result<VideoQualityPage, String>,
        out: &mut Value,
    ) -> Result<VideoQualityPage, String> {
        let mut selected = root.to_owned();
        if self.taps.len() >= MAX_EXTRACTORS {
            return Err(INVALID.into());
        }
        for (index, tap) in self.taps.iter().enumerate() {
            out["stage"] = json!("extractorChoice");
            out["extractorStep"] = (index + 1).into();
            match page {
                Ok(ref menu) => selected = tap.choose(&menu.choices)?.to_owned(),
                Err(ref code) if code == DENIED && tap.label.is_none() => {}
                Err(error) => return Err(error),
            }
            out["stage"] = json!("extractorReview");
            let plan = resolver::review(self.dir, self.catalog, self.book, &selected)?;
            if let Some(plan) = plan {
                if plan.source_id != tap.source || plan.origins != tap.origins {
                    return Err(DENIED.into());
                }
                out["stage"] = json!("extractorLookup");
                let (result, statuses) = observe_http_statuses(|| {
                    resolver::fetch(
                        self.dir,
                        self.catalog,
                        VideoResolutionRequest {
                            book_url: self.book.into(),
                            choice_id: selected.clone(),
                            page: 0,
                            token: plan.token,
                            operation_id: format!("probe.extractor.{index}"),
                        },
                        true,
                    )
                });
                out["extractorHttp"] = json!(statuses);
                page = result;
            } else {
                out["stage"] = json!("offlineExtractor");
                page = video::options(self.dir, self.catalog, self.book, &selected, 0);
            }
        }
        page
    }
}
