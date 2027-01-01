use semver::Version;

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ReleaseCheck {
    pub version: String,
    pub notes: String,
    pub update_available: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppUpdateProgress {
    pub received_bytes: u32,
    pub total_bytes: u32,
    pub cached: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AppUpdateCacheStats {
    pub file_count: u32,
    pub total_bytes: u32,
}

pub(crate) fn version(value: &str) -> Option<Version> {
    let value = value.trim();
    if value.len() > 128 {
        return None;
    }
    let normalized = value.strip_prefix(['v', 'V']).unwrap_or(value);
    if let Ok(parsed) = Version::parse(normalized) {
        return Some(parsed);
    }
    // Accept 4-part platform versions such as Windows FileVersion (1.0.3.5)
    // as semver with build metadata (1.0.3+5).
    let mut parts = normalized.split('.');
    let (Some(major), Some(minor), Some(patch), Some(build), None) = (
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
        parts.next(),
    ) else {
        return None;
    };
    if [major, minor, patch, build]
        .iter()
        .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
    {
        Version::parse(&format!("{major}.{minor}.{patch}+{build}")).ok()
    } else {
        None
    }
}

impl ReleaseCheck {
    pub(crate) fn stable(current: &Version, tag: &str, notes: &str) -> Option<Self> {
        let latest = version(tag)?;
        let published = latest.to_string();
        // The signed release workflow uses the exact tag in both the asset
        // path and its checksum entry. Never normalize a different tag into it.
        if !latest.pre.is_empty()
            || !latest.build.is_empty()
            || tag.strip_prefix('v') != Some(published.as_str())
        {
            return None;
        }
        // The build metadata in Flutter versions does not affect precedence.
        let update_available = latest.cmp_precedence(current).is_gt();
        let mut characters = notes.trim().chars().filter(|ch| {
            matches!(*ch, '\n' | '\t')
                || (!ch.is_control()
                    && !matches!(*ch, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
        });
        let mut notes: String = characters.by_ref().take(12_000).collect();
        if characters.next().is_some() {
            notes.push('…');
        }
        Some(Self {
            version: published,
            notes,
            update_available,
        })
    }
}
