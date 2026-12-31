//! Non-authorizing projection of a validated extractor result. The caller
//! supplies the original episode binding and the current, owner-scoped
//! directory. Dispatch still reopens the installation and its grants.
use super::{
    ExtractorTarget, INVALID, MAX_EXTRACTORS, delegation, extractor_menu, extractor_reference,
};
use crate::{
    content::{Response, Segment, Track},
    repository::{ExtractorDirectory, InstalledWasmSource, is_valid_source_id},
};
use serde::Serialize;

const STALE: &str = "source.stale";
const EXPIRED: &str = "source.expired";
const LIMIT: &str = "source.limit";
const DENIED: &str = "source.permission";

/// The binding comes from the approved root work, episode and selected
/// parent chain, never from a guest. The trail includes the current emitter.
#[derive(Clone, Copy)]
pub struct Scope<'a> {
    pub parent_binding: &'a str,
    pub emitter: &'a str,
    pub revision: &'a str,
    pub request_key: &'a str,
    pub primary: &'a str,
    pub trail: &'a [&'a str],
    pub expires_at: Option<u64>,
    /// Only when matching an existing child ID, keep enough evidence to
    /// report its expiry. A preview never needs to enumerate expired rows.
    pub selecting: bool,
}

/// Direct tracks and captions stay in their original segment. The presence
/// of a route never implies that any installation is available.
pub struct Group<'a> {
    pub segment: &'a Segment,
    pub direct: Vec<&'a Track>,
    pub alternatives: Vec<Alternative<'a>>,
}

pub struct Alternative<'a> {
    pub track: &'a Track,
    pub installation: &'a InstalledWasmSource,
    pub tied: bool,
    pub requested_origin: Option<String>,
    binding: Binding<'a>,
    until: Option<u64>,
}

// Maintain the app's extract/choice/v1 serialization and stable IDs.
#[derive(Clone, Copy, PartialEq, Eq, Serialize)]
struct Binding<'a>(
    &'static str,
    &'a str,
    &'a str,
    &'a str,
    &'a str,
    &'a str,
    &'a str,
    (
        &'a str,
        &'a str,
        &'a Option<String>,
        &'a Option<String>,
        &'a Option<String>,
    ),
    &'a str,
    (&'a str, &'a str, &'a [String]),
);

/// In-memory selection proof. Do not store it in history or accept it from
/// a guest. The host still compares the broadcast guide and approved plan.
pub struct Selection {
    identity: Vec<u8>,
    version: u32,
    expires_at: Option<u64>,
    seekable: bool,
    cast: bool,
    download: bool,
}

impl Alternative<'_> {
    /// Pass to the existing broadcast selection function with the unchanged
    /// guide and track. The projection grants no permission by itself.
    pub fn binding(&self) -> impl Serialize + '_ {
        &self.binding
    }

    pub fn select(&self) -> Result<Selection, String> {
        Ok(Selection {
            identity: serde_json::to_vec(&self.binding).map_err(|_| INVALID)?,
            version: self.installation.version,
            expires_at: self.until,
            seekable: self.track.seekable,
            cast: self.track.cast && !self.track.adaptive,
            download: self.track.download,
        })
    }
}

pub struct Menu<'a> {
    pub groups: Vec<Group<'a>>,
    pub expired: Vec<Expired<'a>>,
}

/// A stale ID may be recognized, but no installation can be selected here.
pub struct Expired<'a> {
    pub track: &'a Track,
    binding: Binding<'a>,
}

impl Expired<'_> {
    pub fn binding(&self) -> impl Serialize + '_ {
        &self.binding
    }
}

pub struct Selected<'a> {
    pub track: &'a Track,
    pub installation: &'a InstalledWasmSource,
    pub expires_at: Option<u64>,
    pub seekable: bool,
    pub cast: bool,
    pub download: bool,
}

impl Selection {
    /// Only accept a newly validated result and the current owner directory.
    /// Reordering is harmless. A vanished branch, changed install, new episode
    /// or collapse to a plain redirect must never choose a replacement.
    pub fn reselect<'a>(
        &self,
        reply: &'a Response,
        directory: &'a ExtractorDirectory,
        scope: Scope<'a>,
        now: u64,
    ) -> Result<Selected<'a>, String> {
        discover(
            reply,
            directory,
            Scope {
                selecting: true,
                ..scope
            },
            now,
        )?
        .ok_or(STALE)?
        .reselect(self, now)
    }
}

impl<'a> Menu<'a> {
    fn reselect(&self, saved: &Selection, now: u64) -> Result<Selected<'a>, String> {
        if saved.expires_at.is_some_and(|t| t <= now) {
            return Err(EXPIRED.into());
        }
        for expired in &self.expired {
            if serde_json::to_vec(&expired.binding).map_err(|_| INVALID)? == saved.identity {
                return Err(EXPIRED.into());
            }
        }
        let mut matched = None;
        for branch in self.groups.iter().flat_map(|g| &g.alternatives) {
            if branch.installation.version != saved.version
                || serde_json::to_vec(&branch.binding).map_err(|_| INVALID)? != saved.identity
            {
                continue;
            }
            if matched.is_some() {
                return Err(INVALID.into());
            }
            let until = saved.expires_at.into_iter().chain(branch.until).min();
            if until.is_some_and(|t| t <= now) {
                return Err(EXPIRED.into());
            }
            matched = Some(Selected {
                track: branch.track,
                installation: branch.installation,
                expires_at: until,
                seekable: saved.seekable && branch.track.seekable,
                cast: saved.cast && branch.track.cast && !branch.track.adaptive,
                download: saved.download && branch.track.download,
            });
        }
        matched.ok_or_else(|| STALE.into())
    }
}

/// A single unambiguous redirect is left to delegation. A tie on a single
/// host reference needs an explicit choice. A genuine menu remains a menu,
/// including when only direct siblings survive. No resolver runs here.
pub fn discover<'a>(
    reply: &'a Response,
    directory: &'a ExtractorDirectory,
    scope: Scope<'a>,
    now: u64,
) -> Result<Option<Menu<'a>>, String> {
    project(reply, scope, now, |target| directory.candidates(target))
}

fn project<'a>(
    reply: &'a Response,
    scope: Scope<'a>,
    now: u64,
    candidates: impl Fn(&ExtractorTarget<'_>) -> Vec<&'a InstalledWasmSource>,
) -> Result<Option<Menu<'a>>, String> {
    if scope.trail.is_empty() || scope.trail.len() > MAX_EXTRACTORS {
        return Err(LIMIT.into());
    }
    if scope.trail.last().copied() != Some(scope.emitter)
        || !matches!(scope.primary, "audio" | "video")
        || scope.trail.iter().enumerate().any(|(index, id)| {
            !is_valid_source_id(id)
                || scope.trail[..index]
                    .iter()
                    .any(|old| old.eq_ignore_ascii_case(id))
        })
        || scope.parent_binding.is_empty()
        || scope.parent_binding.len() > 1024
        || scope.revision.is_empty()
        || scope.revision.len() > 256
        || scope.request_key.starts_with("links.v1.svc.")
    {
        return Err(DENIED.into());
    }
    if scope.request_key.is_empty() || reply.work.key != scope.request_key {
        return Err(STALE.into());
    }
    if scope.expires_at.is_some_and(|t| t <= now) {
        return Err(EXPIRED.into());
    }
    if reply.kind != "content" || reply.version != crate::content::VERSION {
        return Err(INVALID.into());
    }
    let many = extractor_menu(reply, true)?;
    let mut tie = None;
    if !many {
        let Some(single) = delegation(reply, true)? else {
            return Ok(None);
        };
        if single.expires_at.is_some_and(|t| t <= now) {
            return Err(EXPIRED.into());
        }
        if single.kind != scope.primary {
            return Err(DENIED.into());
        }
        let (target, _) = extractor_reference(single.deferred_key.as_deref().ok_or(INVALID)?)?;
        let installs = candidates(&target);
        if installs.len() < 2 {
            if scope.trail.len() == MAX_EXTRACTORS {
                return Err(LIMIT.into());
            }
            if installs.iter().any(|row| {
                scope
                    .trail
                    .iter()
                    .any(|id| id.eq_ignore_ascii_case(&row.id))
            }) {
                return Err(DENIED.into());
            }
            return Ok(None);
        }
        tie = Some(installs);
    }
    let [part] = reply.work.parts.as_slice() else {
        return Err(INVALID.into());
    };
    let mut remaining = 64usize;
    let mut groups = Vec::new();
    let mut expired = Vec::new();
    for segment in &part.segments {
        if segment.kind != scope.primary {
            continue;
        }
        let mut group = Group {
            segment,
            direct: Vec::new(),
            alternatives: Vec::new(),
        };
        for track in &segment.tracks {
            let elapsed = track.expires_at.is_some_and(|t| t <= now);
            if elapsed && !scope.selecting {
                continue;
            }
            let Some(handle) = track.deferred_key.as_deref() else {
                if !elapsed {
                    group.direct.push(track);
                }
                continue;
            };
            if scope.trail.len() == MAX_EXTRACTORS {
                continue;
            }
            let (target, _) = extractor_reference(handle)?;
            let installs = tie.take().unwrap_or_else(|| candidates(&target));
            let tied = installs.len() > 1;
            // No partial tie. Ineligible or expired groups cannot starve
            // usable siblings and direct tracks spend no extractor budget.
            if installs.len() > 16 {
                continue;
            }
            let usable = installs
                .into_iter()
                .filter(|row| {
                    !scope
                        .trail
                        .iter()
                        .any(|id| id.eq_ignore_ascii_case(&row.id))
                })
                .collect::<Vec<_>>();
            if !elapsed {
                if usable.len() > remaining {
                    continue;
                }
                remaining -= usable.len();
            }
            for row in usable {
                let binding = Binding(
                    "extract/choice/v1",
                    scope.parent_binding,
                    scope.emitter,
                    scope.revision,
                    &reply.work.key,
                    &part.key,
                    &segment.key,
                    (
                        &track.key,
                        &track.kind,
                        &track.edition,
                        &track.language,
                        &track.server,
                    ),
                    handle,
                    (&row.id, &row.sha256, &row.approved_origins),
                );
                if elapsed {
                    // At most 16 handles with 16 eligible installations each.
                    // They cannot consume a live sibling's display budget.
                    expired.push(Expired { track, binding });
                    continue;
                }
                group.alternatives.push(Alternative {
                    track,
                    installation: row,
                    tied,
                    binding,
                    requested_origin: match &target {
                        ExtractorTarget::Origin(origin) => Some(origin.clone()),
                        ExtractorTarget::Id(_) => None,
                    },
                    until: scope.expires_at.into_iter().chain(track.expires_at).min(),
                });
            }
        }
        if !group.direct.iter().any(|t| t.kind == scope.primary) {
            group.direct.clear();
        }
        if !group.direct.is_empty() || !group.alternatives.is_empty() {
            groups.push(group);
        }
    }
    Ok(Some(Menu { groups, expired }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        content::{Part, Work},
        repository::InstalledWasmSource,
    };

    fn install(id: &str) -> InstalledWasmSource {
        InstalledWasmSource {
            id: id.into(),
            name: "Mirror".into(),
            lang: "en".into(),
            version: 1,
            abi: 1,
            nsfw: false,
            enabled: true,
            sha256: "a".repeat(64),
            approved_origins: vec!["https://media.example.test".into()],
            cover_origins: vec![],
            repository_url: None,
            wasm_filename: "demo.wasm".into(),
            description: String::new(),
        }
    }

    fn scope() -> Scope<'static> {
        Scope {
            parent_binding: "episode-2",
            emitter: "demo.source",
            revision: "rev-1",
            request_key: "part_2",
            primary: "video",
            trail: &["demo.source"],
            expires_at: Some(300),
            selecting: false,
        }
    }

    fn reply() -> Response {
        let branch = Track {
            key: "mirror".into(),
            label: "Server".into(),
            kind: "video".into(),
            deferred_key: Some("extract/host/media.example.test/asset2".into()),
            expires_at: Some(200),
            ..Track::default()
        };
        let fallback = Track {
            key: "local".into(),
            label: "Original".into(),
            kind: "video".into(),
            url: Some("https://media.example.test/clip.mp4".into()),
            ..Track::default()
        };
        let segment = Segment {
            key: "language".into(),
            kind: "video".into(),
            tracks: vec![branch, fallback],
            ..Segment::default()
        };
        Response {
            kind: "content".into(),
            version: 1,
            work: Work {
                key: "part_2".into(),
                kind: "series".into(),
                parts: vec![Part {
                    key: "selected".into(),
                    kind: "episode".into(),
                    segments: vec![segment],
                    ..Part::default()
                }],
                ..Work::default()
            },
            next_cursor: None,
        }
    }

    #[test]
    fn deferred_install_selection_is_independent_of_order_and_direct_fallback() {
        let a = install("demo.a");
        let b = install("demo.b");
        let mut page = reply();
        let saved = {
            let menu = project(&page, scope(), 100, |_| vec![&a, &b])
                .expect("valid menu")
                .expect("mixed results");
            assert_eq!(menu.groups[0].direct[0].key, "local");
            let branch = &menu.groups[0].alternatives[1];
            assert!(branch.tied);
            branch.select().expect("selection")
        };
        page.work.parts[0].segments[0].tracks.reverse();
        let fresh = project(&page, scope(), 110, |_| vec![&b, &a])
            .expect("valid")
            .expect("menu");
        let chosen = fresh.reselect(&saved, 110).expect("same installation");
        assert_eq!(chosen.installation.id, "demo.b");
        assert!(!chosen.cast && !chosen.download);
        assert_eq!(chosen.expires_at, Some(200));
        assert_eq!(fresh.reselect(&saved, 200).err().as_deref(), Some(EXPIRED));
        for invalid in [
            Scope {
                parent_binding: "episode-3",
                ..scope()
            },
            Scope {
                revision: "rev-2",
                ..scope()
            },
        ] {
            let changed = project(&page, invalid, 110, |_| vec![&b])
                .expect("valid")
                .expect("menu");
            assert_eq!(changed.reselect(&saved, 110).err().as_deref(), Some(STALE));
        }
        let mut replaced = install("demo.b");
        replaced.sha256 = "b".repeat(64);
        let changed = project(&page, scope(), 110, |_| vec![&a, &replaced])
            .expect("valid")
            .expect("menu");
        assert_eq!(changed.reselect(&saved, 110).err().as_deref(), Some(STALE));
        let mut changed = install("demo.b");
        changed
            .approved_origins
            .push("https://other.example.test".into());
        let revised = project(&page, scope(), 110, |_| vec![&changed])
            .expect("valid")
            .expect("menu");
        assert_eq!(revised.reselect(&saved, 110).err().as_deref(), Some(STALE));
    }

    #[test]
    fn unavailable_or_looping_routes_never_displace_a_direct_sibling() {
        let page = reply();
        let closed = ExtractorDirectory::default();
        let fallback = discover(&page, &closed, scope(), 100)
            .expect("valid")
            .expect("menu");
        assert!(fallback.groups[0].alternatives.is_empty());
        assert_eq!(fallback.groups[0].direct.len(), 1);
        let visited = install("demo.source");
        let menu = project(&page, scope(), 100, |_| vec![&visited])
            .expect("valid")
            .expect("menu");
        assert!(menu.groups[0].alternatives.is_empty());
        let earlier = (1..MAX_EXTRACTORS)
            .map(|n| format!("hop{n}"))
            .collect::<Vec<_>>();
        let trail = earlier
            .iter()
            .map(String::as_str)
            .chain(["demo.source"])
            .collect::<Vec<_>>();
        let full = Scope {
            trail: &trail,
            ..scope()
        };
        let menu = project(&page, full, 100, |_| panic!("no further lookup"))
            .expect("valid")
            .expect("direct group");
        assert_eq!(menu.groups[0].direct.len(), 1);
        let repeat = Scope {
            trail: &["Demo.Source", "demo.source"],
            ..scope()
        };
        assert!(discover(&page, &closed, repeat, 100).is_err());
        let expired = project(&page, scope(), 200, |_| panic!("no expired lookup"))
            .expect("valid")
            .expect("direct group");
        assert!(expired.groups[0].alternatives.is_empty());
        assert_eq!(
            discover(&page, &closed, scope(), 300).err().as_deref(),
            Some(EXPIRED)
        );
    }

    #[test]
    fn ambiguous_destination_is_never_a_new_single_redirect_on_replay() {
        let mut page = reply();
        page.work.parts[0].segments[0].tracks.truncate(1);
        let first = install("one");
        let second = install("two");
        let menu = project(&page, scope(), 50, |_| vec![&first, &second])
            .expect("valid")
            .expect("explicit tie");
        let choice = menu.groups[0].alternatives[1].select().expect("selected");
        let closed = ExtractorDirectory::default();
        assert_eq!(
            choice
                .reselect(&page, &closed, scope(), 75)
                .err()
                .as_deref(),
            Some(STALE)
        );
        assert!(
            project(&page, scope(), 50, |_| vec![&first])
                .expect("legacy")
                .is_none()
        );
    }

    #[test]
    fn shortened_expiry_is_recognized_only_for_the_original_selection() {
        let row = install("demo.media");
        let mut page = reply();
        let proof = {
            let menu = project(&page, scope(), 100, |_| vec![&row])
                .expect("projection")
                .expect("menu");
            menu.groups[0].alternatives[0].select().expect("selection")
        };
        page.work.parts[0].segments[0].tracks[0].expires_at = Some(110);
        let selecting = Scope {
            selecting: true,
            ..scope()
        };
        let expired = project(&page, selecting, 110, |_| vec![&row])
            .expect("projection")
            .expect("menu");
        assert_eq!(expired.expired.len(), 1);
        assert!(expired.groups[0].alternatives.is_empty());
        assert_eq!(expired.groups[0].direct[0].key, "local");
        assert_eq!(
            expired.reselect(&proof, 110).err().as_deref(),
            Some(EXPIRED)
        );
        let other = install("demo.other");
        let replaced = project(&page, selecting, 110, |_| vec![&other])
            .expect("projection")
            .expect("menu");
        assert_eq!(replaced.reselect(&proof, 110).err().as_deref(), Some(STALE));
        let preview = project(&page, scope(), 110, |_| panic!("expired preview"))
            .expect("projection")
            .expect("direct fallback");
        assert!(preview.expired.is_empty());
    }

    #[test]
    fn a_single_host_tie_is_projected_once_and_keeps_existing_selection_bytes() {
        let mut page = reply();
        page.work.parts[0].segments[0].tracks.truncate(1);
        let first = install("demo.a");
        let second = install("demo.b");
        let reads = std::cell::Cell::new(0);
        let menu = project(&page, scope(), 90, |_| {
            reads.set(reads.get() + 1);
            vec![&first, &second]
        })
        .expect("projection")
        .expect("tie");
        assert_eq!(reads.get(), 1);
        let branch = &menu.groups[0].alternatives[1];
        let track = branch.track;
        let legacy = (
            "extract/choice/v1",
            "episode-2",
            "demo.source",
            "rev-1",
            "part_2",
            "selected",
            "language",
            (
                &track.key,
                &track.kind,
                &track.edition,
                &track.language,
                &track.server,
            ),
            "extract/host/media.example.test/asset2",
            (&second.id, &second.sha256, &second.approved_origins),
        );
        assert_eq!(
            serde_json::to_vec(&branch.binding()).expect("host binding"),
            serde_json::to_vec(&legacy).expect("original binding"),
        );
    }
}
