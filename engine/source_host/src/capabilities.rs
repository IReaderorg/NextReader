//! Versioned host operations independent of the kind of content served.
//! Support never grants an origin, session, or permission to run an operation.
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub const INVALID: &str = "source.capabilities";
pub const INCOMPATIBLE: &str = "source.incompatible";
/// Map a reviewed legacy language choice to the illustrated edition path.
pub const ILLUSTRATED_LANGUAGE: &str = "source.illustrated.language";
pub const ILLUSTRATED_INDEX_HINT: &str = "host.illustrated_index_hint";
pub const ILLUSTRATED_CURSOR: &str = "omnira.illustrated.index_cursor.v1";

/// Only public page numbers and optional item offsets are suitable hints.
/// Never reflect a signed continuation URL, service key or opaque cursor.
pub fn illustrated_index_hint(raw: &str) -> bool {
    let valid = |v: &str| {
        !v.is_empty()
            && v.len() <= 10
            && v.bytes().all(|c| c.is_ascii_digit())
            && v.parse::<u32>().is_ok()
    };
    match raw.split_once('.') {
        Some((page, offset)) => valid(page) && valid(offset),
        None => valid(raw),
    }
}
/// A reader can review an HTTPS service for one selected playback lookup.
/// Declaring this feature never grants a catalog or extractor network access.
pub const PLAYBACK_SERVICES: &str = "source.playback_services";
/// Independently query subtitles on a selected, reviewed playback service.
pub const SUBTITLE_PROVIDERS: &str = "source.subtitle_providers";
/// A reviewed catalog may nominate a resolver for an individual server.
pub const PLAYBACK_PROVIDERS: &str = "source.playback_providers";
pub const EXTRACTOR_ROUTING: &str = "host.extractor_routing";
pub const EXTRACTOR_CHOICES: &str = "host.extractor_choices";
pub const EXTRACTOR_CONTEXT: &str = "host.extractor_context";
pub const PLAYBACK_CONTEXT: &str = "host.playback_context";
/// Selected, bounded same-origin GET sequences. Never enables a new origin.
pub const PLAYBACK_STEPS: &str = "host.playback_steps";
/// Keep captions local to the selected rendition group, within one response.
pub const PLAYBACK_EDITIONS: &str = "host.playback_editions";
/// Explicit, default-off catalog switches during a reviewed playback index only.
pub const PLAYBACK_SWITCHES: &str = "host.playback_switches";
/// Volatile guest cursors within a single host-driven playback index walk.
pub const INDEX_CONTINUATIONS: &str = "host.index_continuations";
pub const PLAYBACK_EXCHANGE: &str = "host.playback_exchange";
/// Public poster suggestions may be omitted independently of a work.
/// Negotiation does not declare, disclose or grant any origins.
pub const COVER_ORIGINS: &str = "host.cover_origins";

/// Exact contracts implemented by this host. A later version can coexist
/// with the same operation at version 1 while older guests still use it.
pub const SUPPORTED: &[(&str, u32)] = &[
    ("source.ireader", 1),
    ("host.http", 1),
    ("host.http", 2),
    ("host.http.write", 1),
    ("host.http.cookies", 1),
    ("host.http.csrf", 1),
    ("host.http.bearer", 1),
    (crate::accounts::ID, crate::accounts::VERSION),
    (crate::dependencies::ID, crate::dependencies::VERSION),
    ("host.http.sse", 1),
    ("host.http.websocket", 1),
    ("host.utilities", 1),
    ("host.chapter_html", 1),
    ("host.html_rows", 1),
    ("host.json_projection", 1),
    ("host.json_projection", 2),
    ("host.pagination", 1),
    (COVER_ORIGINS, 1),
    ("host.dates", 1),
    ("host.html", 1),
    ("host.settings", 1),
    (crate::preferences::ID, crate::preferences::VERSION),
    (crate::content::ID, crate::content::VERSION),
    (crate::content::RESOLVE_ID, crate::content::VERSION),
    (crate::content::ILLUSTRATED_ID, crate::content::VERSION),
    (ILLUSTRATED_LANGUAGE, 1),
    (ILLUSTRATED_INDEX_HINT, 1),
    (crate::content::PLAYBACK_INDEX_ID, crate::content::VERSION),
    (crate::content::PLAYBACK_LINKS_ID, crate::content::VERSION),
    (PLAYBACK_SERVICES, 1),
    (SUBTITLE_PROVIDERS, 1),
    (PLAYBACK_PROVIDERS, 1),
    (PLAYBACK_CONTEXT, 1),
    (PLAYBACK_STEPS, 1),
    (PLAYBACK_EDITIONS, 1),
    (PLAYBACK_SWITCHES, 1),
    (INDEX_CONTINUATIONS, 1),
    (PLAYBACK_EXCHANGE, 1),
    (EXTRACTOR_ROUTING, 1),
    (EXTRACTOR_CHOICES, 1),
    (EXTRACTOR_CONTEXT, 1),
    (crate::storyboard::ID, crate::storyboard::VERSION),
    ("source.filters", 1),
    (crate::broadcast::ID, crate::broadcast::VERSION),
    (crate::updates::ID, crate::updates::VERSION),
    (crate::discovery::ID, crate::discovery::VERSION),
    ("source.metadata", 1),
    ("source.extractor", 1),
    (crate::content::EXTRACTOR_ONLY_ID, crate::content::VERSION),
    ("source.media", omnira_source_sdk::media::VERSION),
    ("source.page", omnira_source_sdk::page::VERSION),
];

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Capability {
    pub id: String,
    pub version: u32,
    #[serde(default)]
    pub required: bool,
}

/// An empty report means no additional contract was requested. Existing
/// ABI 1 imports and media/page advertisements keep their original meaning.
#[derive(Clone, Debug, Default, Eq, PartialEq, Serialize)]
pub struct Negotiation {
    pub enabled: Vec<Capability>,
    pub skipped: Vec<Capability>,
}

/// Versioned prerequisites shared by activation and the author's compatibility
/// report. A capability is usable only if the guest declared each prerequisite
/// and the host recognizes all of them at the requested versions.
pub fn prerequisites(id: &str, version: u32) -> &'static [(&'static str, u32)] {
    match (id, version) {
        (
            "host.http.write"
            | "host.http.cookies"
            | "host.http.bearer"
            | "host.http.sse"
            | "host.http.websocket",
            1,
        ) => &[("host.http", 2)],
        ("host.http.csrf", 1) => &[("host.http", 2), ("host.http.cookies", 1)],
        (crate::accounts::ID, 1) => &[("host.http", 2), ("host.http.bearer", 1)],
        (
            crate::content::ILLUSTRATED_ID
            | crate::content::PLAYBACK_INDEX_ID
            | crate::content::PLAYBACK_LINKS_ID,
            1,
        ) => &[(crate::content::RESOLVE_ID, 1)],
        (ILLUSTRATED_LANGUAGE | ILLUSTRATED_INDEX_HINT, 1) => {
            &[(crate::content::ILLUSTRATED_ID, 1)]
        }
        (INDEX_CONTINUATIONS, 1) => &[
            ("host.pagination", 1),
            (crate::content::PLAYBACK_INDEX_ID, 1),
        ],
        (PLAYBACK_PROVIDERS | PLAYBACK_SWITCHES | SUBTITLE_PROVIDERS, 1) => {
            &[(PLAYBACK_SERVICES, 1)]
        }
        (PLAYBACK_CONTEXT | PLAYBACK_STEPS, 1) => &[(PLAYBACK_PROVIDERS, 1)],
        (PLAYBACK_EDITIONS, 1) => &[(PLAYBACK_STEPS, 1)],
        (EXTRACTOR_CHOICES, 1) => &[(EXTRACTOR_ROUTING, 1)],
        (EXTRACTOR_CONTEXT, 1) => &[
            (crate::content::EXTRACTOR_ONLY_ID, 1),
            (crate::content::RESOLVE_ID, 1),
        ],
        (PLAYBACK_EXCHANGE, 1) => &[
            (PLAYBACK_CONTEXT, 1),
            ("host.http.write", 1),
            ("host.http", 2),
        ],
        (PLAYBACK_SERVICES, 1) => &[
            (crate::content::PLAYBACK_INDEX_ID, 1),
            (crate::content::PLAYBACK_LINKS_ID, 1),
            (crate::preferences::ID, 1),
        ],
        (crate::content::EXTRACTOR_ONLY_ID, 1) => &[("source.extractor", 1)],
        (
            "source.extractor"
            | EXTRACTOR_ROUTING
            | "source.metadata"
            | crate::broadcast::ID
            | crate::content::RESOLVE_ID
            | crate::storyboard::ID,
            1,
        ) => &[(crate::content::ID, 1)],
        _ => &[],
    }
}

impl Negotiation {
    /// Only a dedicated online resolver without an account context can
    /// nominate a stream host outside its own network grant.
    pub fn public_stream_extractor(&self) -> bool {
        self.extractor_only()
            && self
                .enabled
                .iter()
                .any(|f| f.id == crate::content::RESOLVE_ID && f.version == 1)
            && !self.enabled.iter().any(|f| f.id == EXTRACTOR_CONTEXT)
    }

    pub fn extractor_choices(&self) -> bool {
        [EXTRACTOR_ROUTING, EXTRACTOR_CHOICES].iter().all(|id| {
            self.enabled
                .iter()
                .any(|entry| entry.id == *id && entry.version == 1)
        })
    }

    pub(crate) fn optional_covers(&self) -> bool {
        self.enabled
            .iter()
            .any(|entry| entry.id == COVER_ORIGINS && entry.version == 1)
    }

    /// An explicit restriction on catalog operations. This role grants no
    /// authority to resolve a reference, open a connection or reuse a session.
    pub fn extractor_only(&self) -> bool {
        self.enabled.iter().any(|entry| {
            entry.id == crate::content::EXTRACTOR_ONLY_ID
                && entry.version == crate::content::VERSION
        })
    }

    /// A target report can remove support, never enable a declaration this
    /// runtime skipped. Required entries in `skipped` block activation.
    pub fn restricted_to(&self, advertised: impl Fn(&str, u32) -> bool) -> Self {
        let mut report = Self {
            enabled: Vec::new(),
            skipped: self.skipped.clone(),
        };
        for feature in &self.enabled {
            if advertised(&feature.id, feature.version) {
                report.enabled.push(feature.clone());
            } else {
                report.skipped.push(feature.clone());
            }
        }
        report.resolve_dependencies();
        report
    }

    fn resolve_dependencies(&mut self) {
        loop {
            let Some(missing) = self.enabled.iter().position(|feature| {
                prerequisites(&feature.id, feature.version)
                    .iter()
                    .any(|(id, version)| {
                        !self
                            .enabled
                            .iter()
                            .any(|entry| entry.id == *id && entry.version == *version)
                    })
            }) else {
                return;
            };
            self.skipped.push(self.enabled.remove(missing));
        }
    }

    pub fn compatible(&self) -> bool {
        !self.skipped.iter().any(|feature| feature.required)
    }
}

pub fn negotiate(
    declarations: impl IntoIterator<Item = Capability>,
) -> Result<Negotiation, String> {
    let mut report = Negotiation::default();
    let mut seen = HashSet::new();
    for entry in declarations {
        if seen.len() >= 32
            || !(1..=64).contains(&entry.id.len())
            || !entry.id.bytes().all(|c| {
                c.is_ascii_lowercase() || c.is_ascii_digit() || matches!(c, b'.' | b'_' | b'-')
            })
            || entry.version == 0
            || !seen.insert(entry.id.clone())
        {
            return Err(INVALID.into());
        }
        // A host that skips this declaration would activate an incomplete package.
        if entry.id == crate::dependencies::ID && !entry.required {
            return Err(INCOMPATIBLE.into());
        }
        if SUPPORTED.contains(&(entry.id.as_str(), entry.version)) {
            report.enabled.push(entry);
        } else if entry.required {
            return Err(INCOMPATIBLE.into());
        } else {
            report.skipped.push(entry);
        }
    }
    report.resolve_dependencies();
    if !report.compatible() {
        return Err(INCOMPATIBLE.into());
    }
    // A known role with missing prerequisites must never silently become
    // a regular source. Unknown optional versions retain ABI 1 skip behavior.
    if report.skipped.iter().any(|entry| {
        entry.id == crate::content::EXTRACTOR_ONLY_ID && entry.version == crate::content::VERSION
    }) || report.extractor_only()
        && report.enabled.iter().any(|entry| {
            // A dedicated service has no catalog fallback on an older host.
            !entry.required
                && matches!(
                    entry.id.as_str(),
                    crate::content::ID | "source.extractor" | crate::content::EXTRACTOR_ONLY_ID
                )
                || matches!(
                    entry.id.as_str(),
                    "source.filters"
                        | "source.page"
                        | "source.media"
                        | "source.metadata"
                        | crate::content::ILLUSTRATED_ID
                        | crate::content::PLAYBACK_INDEX_ID
                        | crate::content::PLAYBACK_LINKS_ID
                        | crate::discovery::ID
                        | crate::updates::ID
                )
        })
    {
        return Err(INCOMPATIBLE.into());
    }
    Ok(report)
}

/// A guest may ask whether an operation/version is understood, never whether
/// a particular account, installation, grant or origin exists on this device.
pub(crate) fn probe(input: &[u8]) -> Result<bool, String> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Probe<'a> {
        op: &'a str,
        version: u32,
        id: Option<&'a str>,
        revision: Option<u32>,
    }
    if input.len() > 256 {
        return Err(INVALID.into());
    }
    let probe: Probe<'_> = serde_json::from_slice(input).map_err(|_| INVALID)?;
    match (probe.op, probe.version, probe.id, probe.revision) {
        ("contract", 1, None, None) => Ok(true),
        ("contract", 1, Some(id), Some(revision)) => Ok(SUPPORTED.contains(&(id, revision))),
        _ => Err(INVALID.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn independent_subtitles_are_optional_and_require_playback_services() {
        let feature = |id: &str| Capability {
            id: id.into(),
            version: 1,
            required: false,
        };
        let subtitles = feature(SUBTITLE_PROVIDERS);
        let report = negotiate([
            subtitles.clone(),
            feature(PLAYBACK_SERVICES),
            feature(crate::content::PLAYBACK_INDEX_ID),
            feature(crate::content::PLAYBACK_LINKS_ID),
            feature(crate::preferences::ID),
            feature(crate::content::RESOLVE_ID),
            feature(crate::content::ID),
        ])
        .expect("service");
        assert!(report.enabled.contains(&subtitles));
        let old = report.restricted_to(|id, _| id != PLAYBACK_SERVICES);
        assert!(old.compatible());
        assert!(old.skipped.contains(&subtitles));
    }

    #[test]
    fn only_numeric_illustrated_cursors_are_supported() {
        for cursor in ["2", "1.256", "8.0", "4294967295.0"] {
            assert!(illustrated_index_hint(cursor));
        }
        for cursor in [
            "",
            "a",
            "1.2.3",
            "12345678901",
            "https://pages.test/1",
            "3?key=value",
            "4294967296",
            "1..",
            ".1",
            "1.",
            "0.-1",
            " 2",
        ] {
            assert!(!illustrated_index_hint(cursor));
        }
    }

    #[test]
    fn page_hint_needs_the_illustrated_resolution_chain() {
        let opt = |id: &str| Capability {
            id: id.into(),
            version: 1,
            required: false,
        };
        let hint = opt(ILLUSTRATED_INDEX_HINT);
        let standalone = negotiate([hint.clone()]).expect("independent hint");
        assert_eq!(standalone.skipped.as_slice(), std::slice::from_ref(&hint));
        let illustrated = negotiate([
            hint.clone(),
            opt(crate::content::ILLUSTRATED_ID),
            opt(crate::content::RESOLVE_ID),
            opt(crate::content::ID),
        ])
        .expect("illustrated selection");
        assert!(illustrated.enabled.contains(&hint));
    }
}
