//! Reader decisions for a single synthetic case. No fixture field accepts a
//! cookie or token. All state is dropped before playing the next module.
use super::fixtures::fields;
use crate::author::Result;
use omnira_source_host::{
    cookies::CookieJar,
    http::Access,
    policy::{NetworkPolicy, validate_public_https_url},
    preferences::Schema,
};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use std::sync::{Arc, Mutex};

const BAD: &str = "invalid access. Use declared HTTPS origins with synthetic per-case grants";
const SETTING: &str = "invalid preference. Supply ordered, visible non-secret keys and values";

#[derive(Clone, Default)]
pub(super) struct Grants {
    pub origins: BTreeMap<String, Site>,
}

#[derive(Clone, Default)]
pub(super) struct Site {
    writes: BTreeSet<String>,
    events: bool,
    sockets: bool,
    cookies: bool,
    bearer: bool,
    refresh: bool,
}

impl Grants {
    pub fn parse(value: Option<&Value>) -> Result<Self> {
        let mut grants = Self::default();
        let Some(value) = value else {
            return Ok(grants);
        };
        let rows = value.as_array().filter(|v| v.len() <= 32).ok_or(BAD)?;
        for row in rows {
            if !fields(
                row,
                &[
                    "origin", "writes", "events", "sockets", "cookies", "bearer", "refresh",
                ],
            ) {
                return Err(BAD);
            }
            let raw = row["origin"].as_str().ok_or(BAD)?;
            let url = validate_public_https_url(raw).map_err(|_| BAD)?;
            let origin = NetworkPolicy::canonical_origin(&url).map_err(|_| BAD)?;
            if origin != raw {
                return Err(BAD);
            }
            let flag = |name: &str| match row.get(name) {
                None => Ok(false),
                Some(value) => value.as_bool().ok_or(BAD),
            };
            let mut site = Site {
                events: flag("events")?,
                sockets: flag("sockets")?,
                cookies: flag("cookies")?,
                bearer: flag("bearer")?,
                refresh: flag("refresh")?,
                ..Site::default()
            };
            if site.refresh && !site.bearer {
                return Err(BAD);
            }
            if let Some(methods) = row.get("writes") {
                for method in methods.as_array().ok_or(BAD)? {
                    let method = method.as_str().ok_or(BAD)?;
                    if !matches!(method, "POST" | "PUT" | "PATCH" | "DELETE")
                        || !site.writes.insert(method.into())
                    {
                        return Err(BAD);
                    }
                }
            }
            if grants.origins.insert(origin, site).is_some() {
                return Err(BAD);
            }
        }
        Ok(grants)
    }

    pub fn session(&self, id: &str, digest: &str) -> Arc<dyn Access> {
        let sites = self
            .origins
            .iter()
            .map(|(origin, site)| {
                let session = Session {
                    jar: site.cookies.then(|| Arc::new(Mutex::new(CookieJar::new()))),
                    replaced: Mutex::new(false),
                    grant: site.clone(),
                };
                (origin.clone(), session)
            })
            .collect();
        Arc::new(Reader {
            id: id.into(),
            digest: digest.into(),
            sites,
        })
    }
}

struct Reader {
    id: String,
    digest: String,
    sites: BTreeMap<String, Session>,
}

struct Session {
    grant: Site,
    replaced: Mutex<bool>,
    jar: Option<Arc<Mutex<CookieJar>>>,
}

impl Reader {
    fn site(&self, id: &str, digest: &str, origin: &str) -> Option<&Session> {
        if self.id != id || self.digest != digest {
            return None;
        }
        self.sites.get(origin)
    }
}

impl Access for Reader {
    fn foreground(&self) -> bool {
        true
    }

    fn allow_sse(&self, id: &str, digest: &str, origin: &str) -> bool {
        self.site(id, digest, origin)
            .is_some_and(|s| s.grant.events)
    }

    fn allow_websocket(&self, id: &str, digest: &str, origin: &str) -> bool {
        self.site(id, digest, origin)
            .is_some_and(|s| s.grant.sockets)
    }

    fn allow_write(&self, id: &str, digest: &str, origin: &str, method: &str) -> bool {
        self.site(id, digest, origin)
            .is_some_and(|s| s.grant.writes.contains(method))
    }

    fn cookies(&self, id: &str, digest: &str, origin: &str) -> Option<Arc<Mutex<CookieJar>>> {
        self.site(id, digest, origin)?.jar.clone()
    }

    fn bearer(&self, id: &str, digest: &str, origin: &str, refresh: bool) -> Option<String> {
        let site = self.site(id, digest, origin)?;
        if !site.grant.bearer {
            return None;
        }
        let mut replaced = site.replaced.lock().ok()?;
        if refresh {
            if *replaced || !site.grant.refresh {
                return None;
            }
            *replaced = true;
        }
        Some(
            if *replaced {
                "offline-replacement"
            } else {
                "offline-original"
            }
            .into(),
        )
    }
}

#[derive(Default)]
pub(super) struct Preferences(Vec<(String, Vec<String>)>);

impl Preferences {
    /// Resolve fixtures never receive arbitrary preferences or values. Only
    /// explicitly named catalog switches are turned on, in this one case.
    pub fn index(value: &Value) -> Result<Self> {
        let names = value
            .as_array()
            .filter(|v| (1..=64).contains(&v.len()))
            .ok_or(SETTING)?;
        let mut seen = BTreeSet::new();
        let mut edits = Vec::with_capacity(names.len());
        for name in names {
            let key = name.as_str().filter(|s| s.len() <= 64).ok_or(SETTING)?;
            let suffix = key.strip_prefix("catalog.").ok_or(SETTING)?;
            if suffix.is_empty()
                || !suffix
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
                || !seen.insert(key)
            {
                return Err(SETTING);
            }
            edits.push((key.to_owned(), vec!["true".to_owned()]));
        }
        Ok(Self(edits))
    }

    pub fn apply_index(
        &self,
        supported: bool,
        schema: Option<&Schema>,
        settings: &mut BTreeMap<String, String>,
    ) -> Result<()> {
        if self.0.is_empty() {
            return Ok(());
        }
        let schema = schema.filter(|_| supported).ok_or(SETTING)?;
        let mut edited = BTreeMap::new();
        self.apply(Some(schema), &mut edited)?;
        if schema.playback_switches(&edited).len() != self.0.len() {
            return Err(SETTING);
        }
        settings.extend(edited);
        Ok(())
    }

    pub fn parse(value: Option<&Value>) -> Result<Self> {
        let Some(value) = value else {
            return Ok(Self::default());
        };
        let rows = value
            .as_array()
            .filter(|rows| rows.len() <= 64)
            .ok_or(SETTING)?;
        let mut edits = Vec::new();
        for row in rows {
            if !fields(row, &["key", "values"]) {
                return Err(SETTING);
            }
            let key = row["key"]
                .as_str()
                .filter(|s| s.len() <= 128)
                .ok_or(SETTING)?;
            let values = row["values"]
                .as_array()
                .filter(|v| v.len() <= 64)
                .ok_or(SETTING)?
                .iter()
                .map(|value| {
                    value
                        .as_str()
                        .filter(|s| s.len() <= 4096)
                        .map(str::to_owned)
                        .ok_or(SETTING)
                })
                .collect::<Result<Vec<_>>>()?;
            edits.push((key.to_owned(), values));
        }
        Ok(Self(edits))
    }

    pub fn apply(
        &self,
        schema: Option<&Schema>,
        settings: &mut BTreeMap<String, String>,
    ) -> Result<()> {
        for (key, values) in &self.0 {
            let schema = schema.ok_or(SETTING)?;
            if !schema
                .items
                .iter()
                .any(|field| field.key == *key && field.editable())
            {
                return Err(SETTING);
            }
            schema.edit(settings, key, values).map_err(|_| SETTING)?;
        }
        Ok(())
    }
}
