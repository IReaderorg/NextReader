//! The host projects eligible alternatives for this exact lookup. The app
//! binds its broadcast guide, original rights and approved selection ID.
//! Neither a menu nor an expired branch can authorize a resolver call.
use super::super::super::EXPIRED;
use super::super::{Grant, INVALID, LIMIT, STALE, broadcast, describe, restrict};
use crate::domain::video::{VideoQuality, VideoQualityPage};
use omnira_source_host::{
    content::{Response, Track},
    dependencies::{MAX_EXTRACTORS, choices},
    repository::{ExtractorDirectory, InstalledWasmSource},
};

pub(super) struct Menu<'a> {
    pub root: &'a Grant,
    pub grant: &'a Grant,
    pub directory: &'a ExtractorDirectory,
    pub binding: &'a str,
    pub request_key: &'a str,
    pub trail: &'a [String],
    pub rights: &'a VideoQuality,
    pub guide: Option<&'a broadcast::Guide>,
}

pub(super) struct Branch {
    pub id: String,
    pub binding: String,
    pub track: Track,
    pub install: InstalledWasmSource,
}

pub(super) enum Projection {
    Single,
    Explicit(Option<Box<Branch>>),
}

fn video_error(code: String) -> String {
    match code.as_str() {
        "source.stale" => STALE.into(),
        "source.expired" => EXPIRED.into(),
        "source.limit" => LIMIT.into(),
        _ => code,
    }
}

impl Menu<'_> {
    pub(super) fn project(
        &self,
        page: &Response,
        selected: &str,
        previews: Option<&mut (u32, &mut VideoQualityPage)>,
    ) -> Result<Projection, String> {
        let trail = self.trail.iter().map(String::as_str).collect::<Vec<_>>();
        let context = choices::Scope {
            parent_binding: self.binding,
            emitter: &self.grant.source_id,
            revision: &self.grant.selection_revision,
            request_key: self.request_key,
            primary: if self.rights.audio_only {
                "audio"
            } else {
                "video"
            },
            trail: &trail,
            expires_at: self
                .rights
                .expires_at
                .map(u64::try_from)
                .transpose()
                .map_err(|_| EXPIRED)?,
            selecting: selected != self.rights.id,
        };
        let Some(menu) = choices::discover(page, self.directory, context, super::unix_seconds()?)
            .map_err(video_error)?
        else {
            return Ok(Projection::Single);
        };
        let [part] = page.work.parts.as_slice() else {
            return Err(INVALID.into());
        };
        let guide = broadcast::Guide::read(&page.work, part)?;
        if !broadcast::same(self.guide, guide.as_ref()) {
            return Err(STALE.into());
        }
        if self.rights.id.len() >= MAX_EXTRACTORS * 64 {
            return Ok(Projection::Explicit(None));
        }

        let parent = self.rights.id.as_str();
        let requested = selected.strip_prefix(parent).ok_or(STALE)?;
        for expired in menu.expired {
            let binding = broadcast::selection(&expired.binding(), guide.as_ref(), expired.track)?;
            if requested.starts_with(&binding) {
                return Err(EXPIRED.into());
            }
        }
        let mut output = previews.filter(|(index, _)| *index == 0 && requested.is_empty());
        let mut choice = None;
        // Existing extract_choice owns terminal tracks and captions in the
        // original segments. Never send an expanded menu through it or charge
        // these installation choices against its direct rendition budget.
        for branch in menu.groups.into_iter().flat_map(|group| group.alternatives) {
            let install = branch.installation;
            if self.grant.uses_source(&install.id) || self.root.uses_source(&install.id) {
                continue;
            }
            let track = branch.track;
            let binding = broadcast::selection(&branch.binding(), guide.as_ref(), track)?;
            let id = format!("{parent}{binding}");
            if requested.starts_with(&binding) {
                if choice.is_some() {
                    return Err(INVALID.into());
                }
                if track.expires_at.is_some_and(super::expired) {
                    return Err(EXPIRED.into());
                }
                // follow() reopens this exact installation under the current
                // registry guard. No preview or caller-supplied row is trusted.
                choice = Some(Box::new(Branch {
                    id,
                    binding,
                    track: track.clone(),
                    install: install.clone(),
                }));
            } else if let Some((_, out)) = &mut output {
                let mut quality = describe(id, &[], track, None, guide.as_ref())?;
                let origin = branch
                    .requested_origin
                    .as_deref()
                    .or_else(|| install.approved_origins.first().map(String::as_str))
                    .ok_or(INVALID)?;
                quality.host = origin.strip_prefix("https://").ok_or(INVALID)?.to_owned();
                if branch.tied {
                    quality.server = Some(install.id.clone());
                }
                restrict(&mut quality, self.rights)?;
                out.choices.push(quality);
            }
        }
        Ok(Projection::Explicit(choice))
    }
}
