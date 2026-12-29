//! Declarative, versioned settings with reversible key migration. Raw credentials
//! are never read from a guest setting or returned as a form value.
use crate::policy::validate_public_https_url;
use serde::Deserialize;
use std::collections::{BTreeMap, HashSet};

pub const ID: &str = "source.preferences";
pub const VERSION: u32 = 1;

#[derive(serde::Serialize, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Schema {
    pub version: u32,
    pub items: Vec<Field>,
}

#[derive(serde::Serialize, Clone, Default, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Field {
    pub key: String,
    pub kind: String,
    pub label: String,
    pub hint: Option<String>,
    pub defaults: Vec<String>,
    pub choices: Vec<Choice>,
    pub min: Option<i32>,
    pub max: Option<i32>,
    pub step: Option<i32>,
    pub limit: Option<u32>,
    pub required: bool,
    pub origin: Option<String>,
    pub when: Option<Condition>,
    pub aliases: Vec<String>,
}

#[derive(serde::Serialize, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Choice {
    pub key: String,
    pub label: String,
}

#[derive(serde::Serialize, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Condition {
    pub key: String,
    pub equals: String,
}

pub(crate) const MAX_BYTES: usize = 64 * 1024;
pub const INVALID: &str = "source.preference.invalid";
const PREFIX: &str = "@reader.";

/// These versioned values are private even when rolling back to a legacy guest.
pub fn reserved(key: &str) -> bool {
    key.starts_with(PREFIX)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    kind: String,
    version: u32,
    schema: Schema,
}

type Settings = BTreeMap<String, String>;

fn valid_name(s: &str) -> bool {
    (1..=64).contains(&s.len())
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'.' | b'-'))
}

fn label(s: &str, max: usize) -> bool {
    !s.trim().is_empty()
        && s.len() <= max
        && !s.chars().any(|c| {
            c.is_control() || matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
        })
}

impl Field {
    pub fn editable(&self) -> bool {
        !matches!(self.kind.as_str(), "group" | "secret" | "login")
    }

    fn init(&mut self) -> Result<(), String> {
        if !valid_name(&self.key)
            || !label(&self.label, 256)
            || self.hint.as_deref().is_some_and(|s| !label(s, 512))
            || self.aliases.len() > 8
            || !self.aliases.iter().all(|name| valid_name(name))
            || self.choices.len() > 64
        {
            return Err(INVALID.into());
        }
        let mut keys = HashSet::new();
        if self.choices.iter().any(|item| {
            !valid_name(&item.key) || !keys.insert(&item.key) || !label(&item.label, 256)
        }) {
            return Err(INVALID.into());
        }
        if self.kind != "slider"
            && (self.min.is_some() || self.max.is_some() || self.step.is_some())
            || !matches!(self.kind.as_str(), "text" | "multi") && self.limit.is_some()
            || !matches!(self.kind.as_str(), "secret" | "login") && self.origin.is_some()
        {
            return Err(INVALID.into());
        }
        let with_choices = matches!(
            self.kind.as_str(),
            "choice" | "multi" | "language" | "region" | "quality" | "server"
        );
        if self.choices.is_empty() == with_choices {
            return Err(INVALID.into());
        }
        match self.kind.as_str() {
            "group" | "login" | "secret" => {
                if self.required || !self.defaults.is_empty() || !self.aliases.is_empty() {
                    return Err(INVALID.into());
                }
                if self.kind != "group" {
                    let origin = self.origin.as_ref().ok_or(INVALID)?;
                    let url = validate_public_https_url(origin).map_err(|_| INVALID)?;
                    if url.origin().ascii_serialization() != *origin {
                        return Err(INVALID.into());
                    }
                }
            }
            "slider" => {
                let min = *self.min.get_or_insert(0);
                let max = *self.max.get_or_insert(100);
                let step = *self.step.get_or_insert(1);
                let span = max.checked_sub(min).ok_or(INVALID)?;
                if span <= 0 || step <= 0 || span % step != 0 || span / step > 1000 {
                    return Err(INVALID.into());
                }
                if self.defaults.is_empty() {
                    self.defaults.push(min.to_string());
                }
            }
            "switch" if self.defaults.is_empty() => self.defaults.push("false".into()),
            "switch" => {}
            "text" => {
                if !(1..=1024).contains(self.limit.get_or_insert(256)) {
                    return Err(INVALID.into());
                }
            }
            "multi" => {
                let max = self.choices.len() as u32;
                if !(1..=max).contains(self.limit.get_or_insert(max)) {
                    return Err(INVALID.into());
                }
            }
            _ if with_choices => {}
            _ => return Err(INVALID.into()),
        }
        if !self.defaults.is_empty() && !self.valid(&self.defaults) {
            return Err(INVALID.into());
        }
        Ok(())
    }

    fn valid(&self, values: &[String]) -> bool {
        if !self.editable() {
            return false;
        }
        if values.is_empty() {
            return !self.required && !matches!(self.kind.as_str(), "switch" | "slider");
        }
        if values.len() != 1 && self.kind != "multi" {
            return false;
        }
        let value = &values[0];
        match self.kind.as_str() {
            "switch" => matches!(value.as_str(), "true" | "false"),
            "slider" => value.parse::<i32>().is_ok_and(|n| {
                let min = self.min.unwrap_or_default();
                n.to_string() == *value
                    && n >= min
                    && n <= self.max.unwrap_or_default()
                    && (n - min) % self.step.unwrap_or(1) == 0
            }),
            "text" => {
                label(value, 4096) && value.chars().count() <= self.limit.unwrap_or(256) as usize
            }
            _ => {
                let mut unique = HashSet::new();
                values.len() <= self.limit.unwrap_or(1) as usize
                    && values
                        .iter()
                        .all(|s| unique.insert(s) && self.choices.iter().any(|c| c.key == *s))
            }
        }
    }

    fn load(&self, map: &Settings, version: u32) -> Vec<String> {
        if !self.editable() {
            return Vec::new();
        }
        let mut best = None;
        for key in std::iter::once(&self.key).chain(&self.aliases) {
            let raw = map
                .iter()
                .filter_map(|(name, raw)| {
                    let (v, field) = name.strip_prefix(PREFIX)?.split_once('.')?;
                    let v = v.parse::<u32>().ok()?;
                    (field == key && v <= version).then_some((v, raw))
                })
                .max_by_key(|(v, _)| *v);
            let Some((v, raw)) = raw.or_else(|| map.get(key).map(|s| (0, s))) else {
                continue;
            };
            if raw.len() > 4096 {
                continue;
            }
            let values = if raw.is_empty() {
                Vec::new()
            } else if self.kind == "multi" {
                let Ok(list) = serde_json::from_str::<Vec<String>>(raw) else {
                    continue;
                };
                list
            } else {
                vec![raw.clone()]
            };
            if self.valid(&values) && best.as_ref().is_none_or(|(last, _)| v > *last) {
                best = Some((v, values));
            }
        }
        best.map(|(_, v)| v)
            .unwrap_or_else(|| self.defaults.clone())
    }

    fn encode(&self, values: &[String]) -> Result<String, String> {
        if self.kind == "multi" {
            serde_json::to_string(values).map_err(|_| INVALID.into())
        } else {
            Ok(values.first().cloned().unwrap_or_default())
        }
    }
}

impl Schema {
    pub(crate) fn decode(bytes: &[u8]) -> Result<Self, String> {
        let reply: Reply = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
        let mut schema = reply.schema;
        if reply.kind != "preferences"
            || reply.version != VERSION
            || !(1..=1_000_000).contains(&schema.version)
            || schema.items.len() > 64
        {
            return Err(INVALID.into());
        }
        let mut keys = HashSet::new();
        let mut available = HashSet::new();
        for field in &mut schema.items {
            field.init()?;
            if !keys.insert(field.key.clone())
                || field.aliases.iter().any(|k| !keys.insert(k.clone()))
            {
                return Err(INVALID.into());
            }
            if let Some(condition) = &field.when
                && (!available.contains(&condition.key) || !label(&condition.equals, 256))
            {
                return Err(INVALID.into());
            }
            if field.editable() {
                available.insert(field.key.clone());
            }
        }
        Ok(schema)
    }

    pub fn fields(&self, stored: &Settings) -> Vec<(Vec<String>, bool)> {
        let mut visible = BTreeMap::new();
        let mut entries = Vec::new();
        for field in &self.items {
            let values = field.load(stored, self.version);
            let show = field.when.as_ref().is_none_or(|condition| {
                visible
                    .get(condition.key.as_str())
                    .is_some_and(|prior: &Vec<String>| prior.contains(&condition.equals))
            });
            if show && field.editable() {
                visible.insert(field.key.as_str(), values.clone());
            }
            entries.push((values, show));
        }
        entries
    }

    pub fn edit(&self, stored: &mut Settings, key: &str, values: &[String]) -> Result<(), String> {
        let field = self
            .items
            .iter()
            .zip(self.fields(stored))
            .find_map(|(f, (_, show))| (f.key == key && show).then_some(f))
            .ok_or(INVALID)?;
        if !field.valid(values) {
            return Err(INVALID.into());
        }
        let encoded = field.encode(values)?;
        let slot = format!("{PREFIX}{}.{key}", self.version);
        if encoded.len() > 4096 || stored.len() >= 128 && !stored.contains_key(&slot) {
            return Err("source.limit".into());
        }
        stored.insert(slot, encoded);
        Ok(())
    }

    /// Only directly edited, opt-in switches from this schema version may
    /// influence a playback index. Do not import aliases, legacy guest writes,
    /// other preferences, credentials, service slots or configuration text.
    pub fn playback_switches(&self, stored: &Settings) -> Settings {
        let mut selected = Settings::new();
        for field in &self.items {
            if field.kind != "switch"
                || !field.key.strip_prefix("catalog.").is_some_and(valid_name)
                || field.when.is_some()
                || field.defaults != ["false"]
            {
                continue;
            }
            let slot = format!("{PREFIX}{}.{}", self.version, field.key);
            if stored.get(&slot).is_some_and(|value| value == "true") {
                selected.insert(slot, "true".into());
            }
        }
        selected
    }

    // Only the active version's resolved, non-secret values reach the guest.
    pub(crate) fn project(&self, saved: &Settings) -> Result<Settings, String> {
        let mut result = saved.clone();
        result.retain(|key, _| !key.starts_with(PREFIX));
        for (field, (values, visible)) in self.items.iter().zip(self.fields(saved)) {
            for alias in &field.aliases {
                result.remove(alias);
            }
            result.remove(&field.key);
            if visible && field.editable() && (!values.is_empty() || field.kind == "multi") {
                result.insert(field.key.clone(), field.encode(&values)?);
            }
        }
        Ok(result)
    }

    pub(crate) fn restore(&self, saved: &mut Settings, guest: Settings) {
        for (key, value) in guest {
            if key.starts_with(PREFIX)
                || self
                    .items
                    .iter()
                    .any(|f| f.key == key || f.aliases.contains(&key))
            {
                continue;
            }
            if saved.len() < 128 || saved.contains_key(&key) {
                saved.insert(key, value);
            }
        }
    }
}

#[test]
fn index_switches_require_explicit_versioned_boolean_opt_in() {
    let switch = |key: &str| Field {
        key: key.into(),
        kind: "switch".into(),
        label: "Optional lookup".into(),
        defaults: vec!["false".into()],
        ..Default::default()
    };
    let schema = Schema {
        version: 2,
        items: vec![
            switch("catalog.identities"),
            switch("playback.provider"),
            Field {
                kind: "text".into(),
                ..switch("catalog.note")
            },
            Field {
                defaults: vec!["true".into()],
                ..switch("catalog.automatic")
            },
            Field {
                when: Some(Condition {
                    key: "catalog.identities".into(),
                    equals: "true".into(),
                }),
                ..switch("catalog.hidden")
            },
        ],
    };
    let mut saved: Settings = [
        ("catalog.identities", "true"),
        ("@reader.1.catalog.identities", "true"),
        ("@reader.2.catalog.note", "true"),
        ("@reader.2.catalog.hidden", "true"),
        ("@reader.2.catalog.automatic", "true"),
        ("@reader.2.playback.provider", "true"),
        ("@reader.2.catalog.identities", "invalid"),
    ]
    .into_iter()
    .map(|(k, v)| (k.to_owned(), v.to_owned()))
    .collect();
    assert!(schema.playback_switches(&saved).is_empty());
    schema
        .edit(&mut saved, "catalog.identities", &["true".into()])
        .expect("opt in");
    let filtered = schema.playback_switches(&saved);
    assert_eq!(
        filtered,
        Settings::from([("@reader.2.catalog.identities".into(), "true".into())])
    );
    assert_eq!(
        schema.project(&filtered).expect("project")["catalog.identities"],
        "true"
    );
    schema
        .edit(&mut saved, "catalog.identities", &["false".into()])
        .expect("opt out");
    assert!(schema.playback_switches(&saved).is_empty());
}
