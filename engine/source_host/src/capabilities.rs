//! Versioned host operations independent of the kind of content served.
//! Support never grants an origin, session, or permission to run an operation.
use serde::{Deserialize, Serialize};
use std::collections::HashSet;

pub const INVALID: &str = "source.capabilities";
pub const INCOMPATIBLE: &str = "source.incompatible";

/// Exact contracts implemented by this host. A later version can coexist
/// with the same operation at version 1 while older guests still use it.
pub const SUPPORTED: &[(&str, u32)] = &[
    ("host.http", 1),
    ("host.http", 2),
    ("host.http.write", 1),
    ("host.http.cookies", 1),
    ("host.http.bearer", 1),
    (crate::accounts::ID, crate::accounts::VERSION),
    ("host.http.sse", 1),
    ("host.utilities", 1),
    ("host.html", 1),
    ("host.settings", 1),
    (crate::preferences::ID, crate::preferences::VERSION),
    (crate::content::ID, crate::content::VERSION),
    (crate::content::RESOLVE_ID, crate::content::VERSION),
    (crate::storyboard::ID, crate::storyboard::VERSION),
    ("source.filters", 1),
    (crate::broadcast::ID, crate::broadcast::VERSION),
    (crate::updates::ID, crate::updates::VERSION),
    (crate::discovery::ID, crate::discovery::VERSION),
    ("source.metadata", 1),
    ("source.extractor", 1),
    ("source.media", nextreader_source_sdk::media::VERSION),
    ("source.page", nextreader_source_sdk::page::VERSION),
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
        if SUPPORTED.contains(&(entry.id.as_str(), entry.version)) {
            report.enabled.push(entry);
        } else if entry.required {
            return Err(INCOMPATIBLE.into());
        } else {
            report.skipped.push(entry);
        }
    }
    if !report.enabled.iter().any(|e| e.id == "host.http" && e.version == 2) {
        for feature in std::mem::take(&mut report.enabled) {
            if matches!(feature.id.as_str(), "host.http.write" | "host.http.cookies" | "host.http.bearer" | "host.http.sse") {
                if feature.required {
                    return Err(INCOMPATIBLE.into());
                }
                report.skipped.push(feature);
            } else {
                report.enabled.push(feature);
            }
        }
    }
    if !report.enabled.iter().any(|e| e.id == "host.http.bearer" && e.version == 1)
        && let Some(index) = report.enabled.iter().position(|e| e.id == crate::accounts::ID)
    {
        let entry = report.enabled.remove(index);
        if entry.required { return Err(INCOMPATIBLE.into()); }
        report.skipped.push(entry);
    }
    if !report.enabled.iter().any(|e| e.id == crate::content::ID) {
        for feature in std::mem::take(&mut report.enabled) {
            if matches!(feature.id.as_str(), "source.extractor" | "source.metadata" | crate::broadcast::ID
                | crate::content::RESOLVE_ID | crate::storyboard::ID) {
                if feature.required {
                    return Err(INCOMPATIBLE.into());
                }
                report.skipped.push(feature);
            } else {
                report.enabled.push(feature);
            }
        }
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
    if input.len() > 256 { return Err(INVALID.into()); }
    let probe: Probe<'_> = serde_json::from_slice(input).map_err(|_| INVALID)?;
    match (probe.op, probe.version, probe.id, probe.revision) {
        ("contract", 1, None, None) => Ok(true),
        ("contract", 1, Some(id), Some(revision)) =>
            Ok(SUPPORTED.contains(&(id, revision))),
        _ => Err(INVALID.into()),
    }
}
