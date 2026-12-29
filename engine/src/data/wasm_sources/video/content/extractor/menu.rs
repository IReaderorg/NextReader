//! Project one selected episode's extractor choices without running any of
//! them. A choice is bound to the exact approved installation at both taps.
use super::super::{Grant, INVALID, STALE, broadcast, describe, restrict};
use crate::domain::video::{VideoQuality, VideoQualityPage};
use omnira_source_host::{
    content::{Response, Track},
    dependencies::{ExtractorTarget, extractor_reference},
    repository::InstalledWasmSource,
};

pub(super) struct Menu<'a> {
    pub root: &'a Grant,
    pub grant: &'a Grant,
    pub binding: &'a str,
    pub rights: &'a VideoQuality,
    pub guide: Option<&'a broadcast::Guide>,
}

pub(super) struct Branch<'a> {
    pub id: String,
    pub binding: String,
    pub track: &'a Track,
    pub install: InstalledWasmSource,
}

impl Menu<'_> {
    pub(super) fn project<'a>(
        &self,
        page: &'a Response,
        selected: &str,
        previews: Option<&mut (u32, &mut VideoQualityPage)>,
    ) -> Result<Option<Branch<'a>>, String> {
        let [part] = page.work.parts.as_slice() else {
            return Err(INVALID.into());
        };
        let guide = broadcast::Guide::read(&page.work, part)?;
        if !broadcast::same(self.guide, guide.as_ref()) {
            return Err(STALE.into());
        }
        let references = part.segments.iter()
            .flat_map(|s| &s.tracks)
            .filter_map(|t| t.deferred_key.as_deref())
            .collect::<Vec<_>>();
        // If the optional registry is unavailable, keep independently
        // playable direct tracks. A stale child ID cannot match those.
        let registrations = self.grant.extractor_choices(&references).unwrap_or_default();
        let mut output = previews.filter(|(index, _)| *index == 0 && selected == self.rights.id);
        let mut choice = None;
        for segment in &part.segments {
            for track in &segment.tracks {
                let Some(handle) = track.deferred_key.as_deref() else {
                    continue;
                };
                let Some(install) = registrations.get(handle) else {
                    continue;
                };
                if self.grant.uses_source(&install.id)
                    || self.root.uses_source(&install.id)
                    || self.rights.audio_only != (track.kind == "audio")
                {
                    continue;
                }
                // Include the parent route, stable work/part/track identities,
                // opaque service key and exact destination, never the row index.
                let binding = broadcast::selection(
                    &(
                        "extract/choice/v1",
                        self.binding,
                        &self.grant.source_id,
                        &self.grant.revision,
                        &page.work.key,
                        &part.key,
                        &segment.key,
                        (&track.key, &track.kind, &track.edition, &track.language, &track.server),
                        handle,
                        (&install.id, &install.sha256, &install.approved_origins),
                    ),
                    guide.as_ref(),
                    track,
                )?;
                let id = format!("{}{binding}", self.rights.id);
                let addressed = selected.starts_with(&id);
                if track.expires_at.is_some_and(super::expired) {
                    if addressed {
                        return Err(super::super::super::EXPIRED.into());
                    }
                    continue;
                }
                if addressed {
                    if choice.is_some() {
                        return Err(INVALID.into());
                    }
                    choice = Some(Branch { id, binding, track, install: install.clone() });
                } else if let Some((_, out)) = &mut output {
                    let mut quality = describe(id, &[], track, None, guide.as_ref())?;
                    quality.host = match extractor_reference(handle)?.0 {
                        ExtractorTarget::Origin(origin) => origin,
                        ExtractorTarget::Id(_) => install.approved_origins.first()
                            .ok_or(INVALID)?.clone(),
                    }.strip_prefix("https://").ok_or(INVALID)?.to_owned();
                    restrict(&mut quality, self.rights)?;
                    out.choices.push(quality);
                }
            }
        }
        Ok(choice)
    }
}
