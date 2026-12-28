//! Optional settings for a single built-in link resolver. These declarations
//! carry no credentials, network origins, arbitrary headers or permissions.
use super::{BTreeMap, MetadataValue, Work};
use crate::capabilities::Failure;

#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub enum LookupFormat {
    #[default]
    Default,
    Json,
    Html,
}

/// Attach only when host.playback_context v1 is available. Anonymous playback
/// remains the default. A temporary cookie jar needs a separate, active grant.
#[derive(Clone, Debug, Default, Eq, PartialEq)]
pub struct PlaybackContext {
    pub accept: LookupFormat,
    pub language: Option<String>,
    /// Use the origin of a successful request for subsequent same-origin GETs.
    pub same_origin_referrer: bool,
    pub temporary_cookies: bool,
}

impl PlaybackContext {
    pub fn valid(&self) -> bool {
        self.language.as_deref().is_none_or(language_tag)
    }

    pub fn key(provider: &str) -> String {
        format!("omnira.playback.context.{provider}")
    }

    /// Keep the provider's original descriptor and existing ABI 1 structs intact.
    pub fn attach(&self, work: &mut Work, provider: &str) -> Result<(), Failure> {
        if !provider_key(provider) || work.metadata.contains_key(&Self::key(provider)) {
            return Err(Failure::InvalidResponse);
        }
        let mut fields = BTreeMap::new();
        match self.accept {
            LookupFormat::Default => {}
            LookupFormat::Json => {
                fields.insert("accept".into(), "json".into());
            }
            LookupFormat::Html => {
                fields.insert("accept".into(), "html".into());
            }
        }
        if let Some(language) = &self.language {
            fields.insert("language".into(), language.clone());
        }
        if self.same_origin_referrer {
            fields.insert("referrer".into(), "same-origin".into());
        }
        if self.temporary_cookies {
            fields.insert("cookies".into(), "temporary".into());
        }
        Self::parse(&fields)?;
        work.metadata.insert(
            Self::key(provider),
            MetadataValue {
                version: 1,
                values: fields,
            },
        );
        Ok(())
    }

    pub fn parse(values: &BTreeMap<String, String>) -> Result<Self, Failure> {
        let mut context = Self::default();
        for (key, value) in values {
            match (key.as_str(), value.as_str()) {
                ("accept", "html") => context.accept = LookupFormat::Html,
                ("accept", "json") => context.accept = LookupFormat::Json,
                ("language", tag) if language_tag(tag) => context.language = Some(value.clone()),
                ("referrer", "same-origin") => context.same_origin_referrer = true,
                ("cookies", "temporary") => context.temporary_cookies = true,
                _ => return Err(Failure::InvalidResponse),
            }
        }
        Ok(context)
    }
}

/// Optional `host.playback_exchange` v1 exchange for a single public service.
/// The selected origin and its write grant are supplied by the reader. The
/// host keeps the short-lived credential between these two HTTP v2 requests.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PlaybackExchange {
    pub bootstrap: String,
    pub field: String,
    pub submit: String,
}

impl PlaybackExchange {
    pub fn key(provider: &str) -> String {
        format!("omnira.playback.exchange.{provider}")
    }

    pub fn valid(&self) -> bool {
        let (path, query) = self
            .bootstrap
            .split_once('?')
            .map_or((self.bootstrap.as_str(), None), |(path, query)| {
                (path, Some(query))
            });
        public_path(path)
            && public_path(&self.submit)
            && path != self.submit
            && query.is_none_or(|raw| {
                raw.len() <= 96
                    && raw.split('&').all(|pair| {
                        pair.split_once('=').is_some_and(|(name, value)| {
                            matches!(name, "realm" | "lang" | "locale" | "region" | "version")
                                && !value.is_empty()
                                && value.len() <= 24
                                && value
                                    .bytes()
                                    .all(|c| c.is_ascii_alphanumeric() || b"_-".contains(&c))
                        })
                    })
            })
            && self.field.len() <= 128
            && self.field.split('.').count() <= 8
            && self.field.split('.').all(|field| {
                (1..=32).contains(&field.len())
                    && field
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || c == b'_')
            })
    }

    /// Propose the two paths, never an origin, token, or account. Guests on
    /// older hosts should leave the title browsable without a playback handle.
    pub fn attach(&self, work: &mut Work, provider: &str) -> Result<(), Failure> {
        let key = Self::key(provider);
        if !provider_key(provider) || work.metadata.contains_key(&key) || !self.valid() {
            return Err(Failure::InvalidResponse);
        }
        let values = BTreeMap::from([
            ("bootstrap".into(), self.bootstrap.clone()),
            ("field".into(), self.field.clone()),
            ("submit".into(), self.submit.clone()),
        ]);
        work.metadata
            .insert(key, MetadataValue { version: 1, values });
        Ok(())
    }

    pub fn parse(values: &BTreeMap<String, String>) -> Result<Self, Failure> {
        let get = |k: &str| values.get(k).cloned().ok_or(Failure::InvalidResponse);
        let exchange = Self {
            bootstrap: get("bootstrap")?,
            field: get("field")?,
            submit: get("submit")?,
        };
        (values.len() == 3 && exchange.valid())
            .then_some(exchange)
            .ok_or(Failure::InvalidResponse)
    }
}

fn public_path(path: &str) -> bool {
    path.len() <= 256
        && path.strip_prefix('/').is_some_and(|relative| {
            relative.split('/').all(|part| {
                !matches!(part, "" | "." | "..")
                    && part
                        .bytes()
                        .all(|c| c.is_ascii_alphanumeric() || b"._-~".contains(&c))
            })
        })
}

fn provider_key(id: &str) -> bool {
    (1..=32).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'_' | b'-'))
}

fn language_tag(tag: &str) -> bool {
    if tag.len() > 16 {
        return false;
    }
    let mut parts = tag.split('-');
    parts.next().is_some_and(|lang| {
        (2..=3).contains(&lang.len()) && lang.bytes().all(|b| b.is_ascii_alphabetic())
    }) && parts.all(|part| {
        (2..=4).contains(&part.len()) && part.bytes().all(|b| b.is_ascii_alphanumeric())
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn service_exchange_only_accepts_bounded_relative_public_requests() {
        let exchange = PlaybackExchange {
            bootstrap: "/token?realm=de".into(),
            field: "data.attributes.token".into(),
            submit: "/playback/v3/session".into(),
        };
        let mut work = Work::default();
        exchange.attach(&mut work, "a").expect("public session");
        let fields = &work.metadata[&PlaybackExchange::key("a")].values;
        assert_eq!(PlaybackExchange::parse(fields), Ok(exchange.clone()));
        for (name, bad) in [
            ("bootstrap", "//other.test/token"),
            ("bootstrap", "/token?key=test"),
            ("bootstrap", "/token?realm="),
            ("bootstrap", "/foo/../token"),
            ("field", "a..token"),
            ("submit", "/playback?x=1"),
            ("submit", "/path%2fother"),
            ("submit", "/token"),
            ("headers", "extra"),
        ] {
            let mut map = fields.clone();
            map.insert(name.into(), bad.into());
            assert!(PlaybackExchange::parse(&map).is_err());
        }
        assert!(exchange.attach(&mut work, "a").is_err());
        assert!(exchange.attach(&mut work, "another.provider").is_err());
    }

    #[test]
    fn playback_context_is_additive_and_never_a_raw_header_channel() {
        let id = "server_one";
        let mut work = Work::default();
        let value = PlaybackContext {
            accept: LookupFormat::Json,
            language: Some("pt-BR".into()),
            same_origin_referrer: true,
            temporary_cookies: false,
        };
        value.attach(&mut work, id).expect("typed request");
        let entry = work
            .metadata
            .get(&PlaybackContext::key(id))
            .expect("context");
        assert_eq!(entry.version, 1);
        assert_eq!(PlaybackContext::parse(&entry.values), Ok(value));
        for (name, value) in [
            ("referer", "https://another.example.org"),
            ("referrer", "https://another.example.org"),
            ("authorization", "arbitrary"),
            ("accept", "*/*"),
            ("language", "en\r\nX: bad"),
            ("language", "en-US,fr"),
            ("cookies", "all"),
        ] {
            let mut values = entry.values.clone();
            values.insert(name.into(), value.into());
            assert!(PlaybackContext::parse(&values).is_err());
        }
        assert!(
            PlaybackContext::default()
                .attach(&mut work, ".other")
                .is_err()
        );
        assert!(PlaybackContext::default().attach(&mut work, id).is_err());
        assert_eq!(work.metadata.len(), 1);
    }
}
