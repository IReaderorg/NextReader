//! Public, reader-selected playback services. No guest setting, default or
//! manifest is a network grant. Playback separately reviews the destinations.
use super::{NetworkPolicy, WasmSourceSelection, sha256_hex, validate_public_https_url};
use crate::domain::source_preferences::SourcePreference;
use omnira_source_host::{
    content::{Work, playback_provider_key},
    preferences::INVALID,
    runtime::playback_provider_title,
};
use std::collections::BTreeMap;

const MANIFEST_LIMIT: usize = 512;
const MEDIA_LIMIT: usize = 1024;
const SLOTS: [u8; 2] = [1, 2];
type Settings = BTreeMap<String, String>;

#[derive(Clone)]
pub(super) struct Service {
    pub slot: u8,
    pub manifest: String,
    pub origin: String,
    /// Only additional origins. The manifest's origin is implicit.
    pub media: Vec<String>,
}

/// An index entry can propose one resolver site for review. It cannot
/// authorize a request, supply headers or add anything to saved settings.
pub(super) fn provider(work: &Work, handle: &str) -> Result<(String, Option<String>), String> {
    const DENIED: &str = "source.permission";
    let key = playback_provider_key(handle).ok_or(DENIED)?;
    let descriptor = work
        .metadata
        .get(&format!("omnira.playback.provider.{key}"))
        .filter(|item| item.version == 1)
        .ok_or(DENIED)?;
    let raw = descriptor.values.get("origin").ok_or(DENIED)?;
    let url = validate_public_https_url(raw).map_err(|_| DENIED)?;
    let origin = NetworkPolicy::reviewable_origin(&url).map_err(|_| DENIED)?;
    let title = descriptor.values.get("title");
    if &origin != raw
        || descriptor.values.len() != 1 + usize::from(title.is_some())
        || title.is_some_and(|value| !playback_provider_title(value))
    {
        return Err(DENIED.into());
    }
    Ok((origin, title.cloned()))
}

// Only conventional public add-on paths. Account-specific configuration
// blobs, opaque invite codes and access tokens do not belong in settings.
fn public_segment(segment: &str) -> bool {
    matches!(
        segment,
        "api"
            | "stremio"
            | "addon"
            | "addons"
            | "public"
            | "catalog"
            | "media"
            | "video"
            | "stream"
            | "streams"
            | "playback"
            | "service"
            | "services"
            | "movies"
            | "series"
            | "anime"
    ) || segment.strip_prefix('v').is_some_and(|version| {
        (1..=3).contains(&version.len()) && version.bytes().all(|b| b.is_ascii_digit())
    })
}

fn service(slot: u8, manifest: &str, media: &str) -> Result<Service, String> {
    if manifest.len() > MANIFEST_LIMIT || media.len() > MEDIA_LIMIT {
        return Err(INVALID.into());
    }
    let url = validate_public_https_url(manifest).map_err(|_| INVALID)?;
    let origin = NetworkPolicy::reviewable_origin(&url).map_err(|_| INVALID)?;
    // Compare the original input too. URL normalization can discard an
    // explicit :443, empty credentials, dot segments or escaped separators.
    let base = url.path().strip_suffix("/manifest.json").ok_or(INVALID)?;
    if manifest != url.as_str()
        || url.query().is_some()
        || base.matches('/').count() > 4
        || !base.split('/').skip(1).all(public_segment)
    {
        return Err(INVALID.into());
    }
    let mut extra = Vec::new();
    if !media.is_empty() {
        for site in media.split(',') {
            let site = site.trim_matches(' ');
            if extra.len() == 6 || site.is_empty() {
                return Err(INVALID.into());
            }
            let target = validate_public_https_url(site).map_err(|_| INVALID)?;
            let exact = NetworkPolicy::reviewable_origin(&target).map_err(|_| INVALID)?;
            if exact != site || exact == origin || extra.contains(&exact) {
                return Err(INVALID.into());
            }
            extra.push(exact);
        }
    }
    Ok(Service {
        slot,
        manifest: manifest.to_owned(),
        origin,
        media: extra,
    })
}

// One private setting per slot replaces its prior review. This non-numeric
// namespace cannot be projected by a versioned guest schema or a raw guest.
fn storage_key(slot: u8) -> String {
    format!("@reader.playback.{slot}.review")
}

fn stamp(
    profile: &str,
    selection: &WasmSourceSelection,
    slot: u8,
    manifest: &str,
    sites: &str,
) -> Result<String, String> {
    let bound = ("playback/v1", profile, selection, slot, manifest, sites);
    Ok(sha256_hex(
        &serde_json::to_vec(&bound).map_err(|_| INVALID)?,
    ))
}

pub(super) fn configured(
    data: &Settings,
    profile: &str,
    selection: &WasmSourceSelection,
) -> Vec<Service> {
    SLOTS
        .into_iter()
        .filter_map(|slot| {
            let raw = data.get(&storage_key(slot))?;
            if raw.len() > 4096 {
                return None;
            }
            let (review, manifest, sites): (&str, &str, &str) = serde_json::from_str(raw).ok()?;
            if stamp(profile, selection, slot, manifest, sites).ok()? != review {
                return None;
            }
            service(slot, manifest, sites).ok()
        })
        .collect()
}

pub(super) fn append_fields(items: &mut Vec<SourcePreference>, services: &[Service]) {
    for slot in SLOTS {
        let current = services.iter().find(|s| s.slot == slot);
        for (field, limit, value) in [
            (
                "manifest",
                MANIFEST_LIMIT,
                current.map(|s| s.manifest.clone()),
            ),
            ("media", MEDIA_LIMIT, current.map(|s| s.media.join(","))),
        ] {
            // UI clients localize the reserved key and review the change.
            let key = format!("@reader.playback.{slot}.{field}");
            items.push(SourcePreference {
                label: key.clone(),
                key,
                kind: "text".into(),
                hint: None,
                values: value.filter(|v| !v.is_empty()).into_iter().collect(),
                choices: Vec::new(),
                min: None,
                max: None,
                step: None,
                limit: Some(limit as u32),
                required_value: false,
                visible: field == "manifest" || current.is_some(),
                origin: None,
            });
        }
    }
}

pub(super) fn edit(
    data: &mut Settings,
    profile: &str,
    selection: &WasmSourceSelection,
    services: &mut Vec<Service>,
    key: &str,
    values: &[String],
) -> Result<(), String> {
    let value = match values {
        [] => "",
        [one] => one.as_str(),
        _ => return Err(INVALID.into()),
    };
    let (slot, field) = match key {
        "@reader.playback.1.manifest" => (1, "manifest"),
        "@reader.playback.1.media" => (1, "media"),
        "@reader.playback.2.manifest" => (2, "manifest"),
        "@reader.playback.2.media" => (2, "media"),
        _ => return Err(INVALID.into()),
    };
    let saved = services.iter().find(|s| s.slot == slot);
    let storage = storage_key(slot);
    if field == "manifest" && value.is_empty() {
        data.remove(&storage);
    } else {
        let next = if field == "media" {
            service(slot, &saved.ok_or(INVALID)?.manifest, value)?
        } else {
            if saved.is_some_and(|s| s.manifest == value) {
                return Ok(());
            }
            // Even another path on the same origin is a new service.
            service(slot, value, "")?
        };
        let sites = next.media.join(",");
        if services
            .iter()
            .any(|other| other.slot != slot && other.manifest == next.manifest)
        {
            return Err(INVALID.into());
        }
        let binding = stamp(profile, selection, slot, &next.manifest, &sites)?;
        let raw = serde_json::to_string(&(binding, next.manifest, sites)).map_err(|_| INVALID)?;
        if raw.len() > 4096 || (data.len() >= 128 && !data.contains_key(&storage)) {
            return Err("source.limit".into());
        }
        data.insert(storage, raw);
    }
    *services = configured(data, profile, selection);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn provider_review_binds_the_selected_key_to_one_canonical_site() {
        let handle = "links.v1.builtin.server.series.tt42.1.2";
        let mut work = Work::default();
        let key = "omnira.playback.provider.server";
        assert!(provider(&work, handle).is_err());
        for site in [
            "https://movie.test/other",
            "https://movie.test?token=fake",
            "https://user@movie.test",
            "https://127.0.0.1",
            "http://movie.test",
            "https://movie.test:443",
            "https://movie.test:8443",
        ] {
            work.metadata.insert(
                key.into(),
                omnira_source_host::content::MetadataValue {
                    version: 1,
                    values: BTreeMap::from([("origin".into(), site.into())]),
                },
            );
            assert!(provider(&work, handle).is_err());
        }
        work.metadata
            .get_mut(key)
            .expect("provider metadata")
            .values = BTreeMap::from([
            ("origin".into(), "https://movie.test".into()),
            ("title".into(), "A public title".into()),
        ]);
        let (site, title) = provider(&work, handle).expect("canonical provider");
        assert_eq!(site, "https://movie.test");
        assert_eq!(title.as_deref(), Some("A public title"));
        assert!(provider(&work, "links.v1.builtin.other.movie.tt42").is_err());
        work.metadata
            .get_mut(key)
            .expect("provider metadata")
            .version = 2;
        assert!(provider(&work, handle).is_err());
        let metadata = work.metadata.get_mut(key).expect("provider metadata");
        metadata.version = 1;
        metadata
            .values
            .insert("title".into(), "https://other.test".into());
        assert!(provider(&work, handle).is_err());
    }

    fn selection() -> WasmSourceSelection {
        WasmSourceSelection {
            source_id: "example.video".into(),
            expected_sha256: "a".repeat(64),
            expected_origins: vec!["https://catalog.test".into()],
            expected_cover_origins: vec![],
        }
    }

    #[test]
    fn service_approval_is_local_to_one_profile_and_installation() {
        let selection = selection();
        let mut data = Settings::new();
        let mut slots = Vec::new();
        let mut change = |key: &str, value: &str| {
            edit(
                &mut data,
                "profile-1",
                &selection,
                &mut slots,
                key,
                &[value.into()],
            )
        };
        change(
            "@reader.playback.1.manifest",
            "https://player.test/v1/manifest.json",
        )
        .expect("approve manifest");
        change(
            "@reader.playback.1.media",
            "https://cdn.test, https://captions.test",
        )
        .expect("approve media origins");
        assert_eq!(configured(&data, "profile-1", &selection)[0].media.len(), 2);
        assert!(configured(&data, "profile-2", &selection).is_empty());
        let mut swapped = selection.clone();
        swapped.expected_sha256 = "b".repeat(64);
        assert!(configured(&data, "profile-1", &swapped).is_empty());
        let mut changed = selection.clone();
        changed.expected_origins.push("https://other.test".into());
        assert!(configured(&data, "profile-1", &changed).is_empty());
        let mut tampered = data.clone();
        let key = storage_key(1);
        tampered.insert(key.clone(), data[&key].replace("cdn.test", "other.test"));
        assert!(configured(&tampered, "profile-1", &selection).is_empty());

        edit(
            &mut data,
            "profile-1",
            &selection,
            &mut slots,
            "@reader.playback.1.manifest",
            &["https://player.test/v2/manifest.json".into()],
        )
        .expect("replace manifest");
        assert!(slots[0].media.is_empty());
        edit(
            &mut data,
            "profile-1",
            &selection,
            &mut slots,
            "@reader.playback.1.manifest",
            &[],
        )
        .expect("clear manifest");
        assert!(data.is_empty() && slots.is_empty());
    }

    #[test]
    fn never_persist_secrets_private_hosts_or_unreviewed_paths() {
        for url in [
            "http://player.test/manifest.json",
            "https://127.0.0.1/manifest.json",
            "https://player.test:443/manifest.json",
            "https://user@player.test/manifest.json",
            "https://player.test/private-profile/manifest.json",
            "https://player.test/a/../manifest.json",
            "https://player.test/manifest.json?account=synthetic",
            "https://player.test/manifest.json#foo",
        ] {
            assert!(service(1, url, "").is_err());
        }
        let manifest = "https://player.test/manifest.json";
        for site in [
            "https://player.test",
            "https://*.cdn.test",
            "https://cdn.test/path",
            "https://cdn.test?a",
            "http://cdn.test",
            "https://cdn.test,https://cdn.test",
        ] {
            assert!(service(1, manifest, site).is_err());
        }
    }
}
