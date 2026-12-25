//! Decode IReader settings without ever joining a URL from one project to
//! a key from another. No parsing error contains the submitted text.
use super::{INVALID, Profile, SyncDefaults, SyncProject as Role, SyncProjectInput};
use base64::{Engine, engine::general_purpose::URL_SAFE_NO_PAD};
use nextreader_source_host::policy::validate_public_https_url;
use serde::Deserialize;
use std::collections::BTreeMap;
use url::Url;

pub(super) const MAX_BYTES: usize = 256 * 1024;

fn clean(value: &str, max: usize) -> Result<&str, String> {
    let value = value.trim();
    if value.is_empty()
        || value.len() > max
        || value.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return Err(INVALID.into());
    }
    Ok(value)
}

pub(crate) fn origin(value: &str) -> Result<String, String> {
    let value = clean(value, 2048)?;
    let (scheme, tail) = value.split_once("://").ok_or(INVALID)?;
    let authority = tail.trim_end_matches('/');
    if authority.is_empty() || authority.contains(['/', '\\', '@', '?', '#', '%']) {
        return Err(INVALID.into());
    }
    let host = match authority.split_once(':') {
        Some((host, port)) => {
            if !port.bytes().all(|byte| byte.is_ascii_digit())
                || !port.parse::<u16>().is_ok_and(|value| value > 0)
            {
                return Err(INVALID.into());
            }
            host
        }
        None => authority,
    };
    // URL parsers normalize alternate numeric spellings to 127.0.0.1.
    // Local HTTP must be an explicit choice in the supplied authority.
    let local = scheme.eq_ignore_ascii_case("http")
        && (host.eq_ignore_ascii_case("localhost") || host == "127.0.0.1");
    let url = Url::parse(value).map_err(|_| INVALID)?;
    if !url.path().trim_matches('/').is_empty()
        || !url.username().is_empty()
        || url.password().is_some()
        || !local && (url.domain().is_none() || validate_public_https_url(value).is_err())
    {
        return Err(INVALID.into());
    }
    Ok(url.origin().ascii_serialization())
}

pub(super) fn link(raw: &str) -> Result<String, String> {
    if raw.trim().is_empty() {
        return Ok(String::new());
    }
    let value = clean(raw, 4096)?;
    if value.contains(['\\', '@', '?', '#']) {
        return Err(INVALID.into());
    }
    validate_public_https_url(value).map_err(|_| INVALID)?;
    Ok(value.to_owned())
}

fn public_key(raw: &str) -> Result<String, String> {
    let key = clean(raw, 16 * 1024)?;
    if !key.bytes().all(|b| b.is_ascii_graphic())
        || key.starts_with("sb_secret_")
        || key.eq_ignore_ascii_case("service_role")
    {
        return Err(INVALID.into());
    }
    // This is a rejection filter only. Decoding a legacy public JWT does
    // not authenticate it or grant permission to access an account.
    if let Some(payload) = key.split('.').nth(1)
        && let Ok(bytes) = URL_SAFE_NO_PAD.decode(payload.trim_end_matches('='))
        && let Ok(claims) = serde_json::from_slice::<serde_json::Value>(&bytes)
        && (claims.get("role").is_some_and(|role| role != "anon") || claims.get("sub").is_some())
    {
        return Err(INVALID.into());
    }
    Ok(key.to_owned())
}

pub(in crate::data) fn pair(
    project: Role,
    url: &str,
    key: &str,
) -> Result<SyncProjectInput, String> {
    Ok(SyncProjectInput {
        project,
        url: origin(url)?,
        anon_key: public_key(key)?,
    })
}

#[derive(Default)]
struct Fields {
    pairs: BTreeMap<Role, (String, String)>,
    proxy: String,
}

fn assign(target: &mut String, value: &str) -> Result<(), String> {
    let value = value.trim();
    if !target.is_empty() && target != value {
        return Err(INVALID.into());
    }
    *target = value.into();
    Ok(())
}

impl Fields {
    fn property(&mut self, field: &str, value: &str) -> Result<(), String> {
        let name = field.trim().to_ascii_lowercase().replace('.', "_");
        if name == "community_proxy_url" {
            return assign(&mut self.proxy, value);
        }
        let Some((name, suffix)) = name.rsplit_once('_') else {
            return Ok(());
        };
        if !matches!(suffix, "url" | "key") {
            return Ok(());
        }
        let role = match name {
            "supabase" | "single_project" | "user_supabase" | "user_supabase_anon"
            | "supabase_anon" => Role::Single,
            "supabase_auth" => Role::Auth,
            "supabase_reading" => Role::Reading,
            "supabase_library" => Role::Library,
            "supabase_book_reviews" => Role::BookReviews,
            "supabase_chapter_reviews" => Role::ChapterReviews,
            "supabase_badges" => Role::Badges,
            "supabase_analytics" | "supabase_community" => Role::Analytics,
            _ => return Ok(()),
        };
        let row = self.pairs.entry(role).or_default();
        assign(
            if suffix == "url" {
                &mut row.0
            } else {
                &mut row.1
            },
            value,
        )
    }

    fn finish(self) -> Result<Profile, String> {
        let mut profile = Profile {
            proxy: link(&self.proxy)?,
            ..Default::default()
        };
        for (role, (url, key)) in self.pairs {
            if !url.trim().is_empty() || !key.trim().is_empty() {
                profile.projects.insert(role, pair(role, &url, &key)?);
            }
        }
        // IReader auth-only property files also supply the single-project
        // fallback for services without an explicit override.
        if let Some(auth) = profile.projects.get(&Role::Auth).cloned() {
            profile
                .projects
                .entry(Role::Single)
                .or_insert(SyncProjectInput {
                    project: Role::Single,
                    ..auth
                });
        }
        Ok(profile)
    }
}

pub(super) fn defaults(data: SyncDefaults) -> Result<Profile, String> {
    if data.projects.len() > Role::ALL.len() {
        return Err(INVALID.into());
    }
    let mut fields = Fields {
        proxy: data.community_proxy_url.unwrap_or_default(),
        ..Default::default()
    };
    for row in data.projects {
        if fields
            .pairs
            .insert(row.project, (row.url, row.anon_key))
            .is_some()
        {
            return Err(INVALID.into());
        }
    }
    fields.finish()
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Portable {
    url: String,
    #[serde(alias = "anonKey")]
    key: String,
    #[serde(default = "first_version")]
    version: u32,
}

fn first_version() -> u32 {
    1
}

pub(super) fn imported(text: &str) -> Result<Profile, String> {
    if text.len() > MAX_BYTES {
        return Err(INVALID.into());
    }
    let text = text.trim();
    let mut fields = Fields::default();
    if text.starts_with('{') {
        let config: Portable = serde_json::from_str(text).map_err(|_| INVALID)?;
        if config.version != 1 {
            return Err(INVALID.into());
        }
        fields.pairs.insert(Role::Single, (config.url, config.key));
    } else {
        for (index, line) in text.lines().enumerate() {
            if index >= 512 {
                return Err(INVALID.into());
            }
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            if line.starts_with("https://") || line.starts_with("http://") {
                fields.property("supabase.url", line)?;
            } else if (line.starts_with("ey") || line.starts_with("sb_")) && line.len() > 24 {
                fields.property("supabase.key", line)?;
            } else if let Some((field, value)) = line.split_once('=') {
                fields.property(field, value)?;
            }
        }
    }
    let profile = fields.finish()?;
    if !profile.projects.contains_key(&Role::Single) {
        return Err(INVALID.into());
    }
    Ok(profile)
}
