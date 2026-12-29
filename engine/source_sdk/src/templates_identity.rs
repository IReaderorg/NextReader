//! Exact joins across public work identifiers and explicit episode tables.
//! Accepts Work::external_ids directly. Provider-specific ID normalization,
//! provenance checks and choice of the reviewed mapping table stay local.
//! No fuzzy titles, inferred seasons, implied translations or network calls.
use crate::capabilities::Failure;
use std::collections::BTreeMap;

const INVALID: Failure = Failure::InvalidResponse;
const MAX_ROWS: usize = 4096;

pub type ExternalIds = BTreeMap<String, String>;

/// A chapter key is the provider's exact public discriminator. It may carry
/// a fractional number or version. Never round it or substitute a row index.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Part<'a> {
    Film,
    Season { season: u32, episode: u32 },
    Absolute(u32),
    Chapter { volume: Option<u32>, key: &'a str },
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Movie,
    Series,
    Anime,
    Illustrated,
}

/// Compare explicitly supplied editions and language tags including absence.
/// Both coordinates must come from the same reviewed mapping row.
#[derive(Clone, Copy)]
pub struct Target<'a> {
    pub kind: Kind,
    pub ids: &'a ExternalIds,
    pub part: Part<'a>,
    pub edition: Option<&'a str>,
    pub language: Option<&'a str>,
}

#[derive(Clone, Copy)]
pub struct Mapping<'a> {
    pub source: Target<'a>,
    pub destination: Target<'a>,
}

fn stable(value: &str) -> bool {
    !matches!(value, "" | "." | "..")
        && value.len() <= 128
        && value.trim() == value
        && !value.contains(char::is_control)
        && !value.contains(['/', '\\', ':', '?', '#', '@', '%'])
}

fn namespace(key: &str) -> bool {
    (1..=64).contains(&key.len())
        && key
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b"._-".contains(&b))
        && key.as_bytes()[0].is_ascii_lowercase()
}

fn valid_ids(ids: &ExternalIds) -> bool {
    (1..=32).contains(&ids.len())
        && ids
            .iter()
            .all(|(key, value)| namespace(key) && stable(value))
}

/// One shared namespace must agree and all other shared namespaces must
/// agree as well. An episode ID must use a different namespace to a work ID.
pub fn agrees(left: &ExternalIds, right: &ExternalIds) -> bool {
    if !valid_ids(left) || !valid_ids(right) {
        return false;
    }
    let mut common = false;
    for (name, value) in left {
        if let Some(candidate) = right.get(name) {
            if candidate != value {
                return false;
            }
            common = true;
        }
    }
    common
}

impl Target<'_> {
    pub fn validate(&self) -> Result<(), Failure> {
        if !valid_ids(self.ids)
            || self.edition.is_some_and(|s| !stable(s))
            || self.language.is_some_and(|tag| {
                tag.len() > 32
                    || tag.split('-').any(|piece| {
                        piece.is_empty()
                            || piece.len() > 8
                            || !piece.bytes().all(|c| c.is_ascii_alphanumeric())
                    })
            })
        {
            return Err(INVALID);
        }
        let valid = match (self.kind, self.part) {
            (Kind::Movie | Kind::Anime, Part::Film) => true,
            (Kind::Series | Kind::Anime, Part::Season { season, episode }) => {
                season <= 999_999 && episode <= 999_999
            }
            (Kind::Anime, Part::Absolute(n)) => n <= 999_999,
            (Kind::Illustrated, Part::Chapter { volume, key }) => {
                volume.is_none_or(|n| n <= 999_999) && stable(key)
            }
            _ => false,
        };
        if valid { Ok(()) } else { Err(INVALID) }
    }

    pub fn matches(&self, other: &Target<'_>) -> bool {
        self.validate().is_ok()
            && other.validate().is_ok()
            && self.kind == other.kind
            && self.part == other.part
            && self.edition == other.edition
            && self.language == other.language
            && agrees(self.ids, other.ids)
    }

    /// Select exactly one reviewed crosswalk row for the original episode.
    /// A row must carry a shared work anchor on both sides. Check both ends
    /// against the caller as well, to prevent transitive ID disagreements.
    pub fn translate<'a>(
        &self,
        table: &[Mapping<'a>],
        destination_namespace: &str,
    ) -> Result<Target<'a>, Failure> {
        self.validate()?;
        if table.len() > MAX_ROWS || !namespace(destination_namespace) {
            return Err(INVALID);
        }
        let mut found = None;
        for row in table {
            if !self.matches(&row.source)
                || !row.destination.ids.contains_key(destination_namespace)
            {
                continue;
            }
            let target = row.destination;
            target.validate()?;
            if self.edition != target.edition || self.language != target.language {
                continue;
            }
            if !agrees(row.source.ids, target.ids)
                || self
                    .ids
                    .iter()
                    .any(|(key, value)| target.ids.get(key).is_some_and(|other| other != value))
            {
                return Err(Failure::Stale);
            }
            match (self.part, target.part) {
                (Part::Film, Part::Film)
                | (Part::Chapter { .. }, Part::Chapter { .. })
                | (
                    Part::Absolute(_) | Part::Season { .. },
                    Part::Absolute(_) | Part::Season { .. },
                ) => {}
                _ => return Err(Failure::Stale),
            }
            if found.replace(target).is_some() {
                return Err(INVALID);
            }
        }
        found.ok_or(Failure::Unavailable)
    }

    /// Select the requested release before enumerating its independent
    /// servers. Distinct server rows are not alternate episode identities.
    pub fn unique<'a, T>(
        &self,
        candidates: &'a [T],
        identify: impl Fn(&'a T) -> Target<'a>,
    ) -> Result<&'a T, Failure> {
        self.validate()?;
        if candidates.len() > MAX_ROWS {
            return Err(INVALID);
        }
        let mut found = None;
        for row in candidates {
            if self.matches(&identify(row)) && found.replace(row).is_some() {
                return Err(INVALID);
            }
        }
        found.ok_or(Failure::Unavailable)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn target(ids: &ExternalIds) -> Target<'_> {
        Target {
            kind: Kind::Anime,
            ids,
            part: Part::Absolute(14),
            edition: Some("original"),
            language: Some("ja"),
        }
    }

    #[test]
    fn explicitly_mapped_special_does_not_leak_to_a_regular_episode() {
        let original = ExternalIds::from([("kitsu".into(), "17".into())]);
        let crosswalk = ExternalIds::from([
            ("kitsu".into(), "17".into()),
            ("imdb".into(), "tt071".into()),
        ]);
        let foreign = ExternalIds::from([("imdb".into(), "tt071".into())]);
        let row = Mapping {
            source: target(&crosswalk),
            destination: Target {
                part: Part::Season {
                    season: 0,
                    episode: 2,
                },
                kind: Kind::Series,
                ..target(&foreign)
            },
        };
        let wanted = target(&original);
        let mapped = wanted.translate(&[row], "imdb").expect("explicit bridge");
        assert!(mapped.matches(&row.destination));
        assert!(!mapped.matches(&Target {
            part: Part::Season {
                season: 1,
                episode: 2
            },
            ..row.destination
        }));
        assert!(wanted.translate(&[row, row], "imdb").is_err());
        assert!(wanted.translate(&[], "imdb").is_err());
        let changed = ExternalIds::from([
            ("kitsu".into(), "17".into()),
            ("imdb".into(), "tt072".into()),
        ]);
        let conflict = Mapping {
            source: target(&changed),
            ..row
        };
        assert!(wanted.translate(&[conflict], "imdb").is_err());
    }

    #[test]
    fn exact_chapter_discriminator_includes_volume_edition_and_language() {
        let ids = ExternalIds::from([("series".into(), "rain".into())]);
        let wanted = Target {
            kind: Kind::Illustrated,
            part: Part::Chapter {
                volume: Some(0),
                key: "2.50",
            },
            ..target(&ids)
        };
        let rows = [
            Target {
                part: Part::Chapter {
                    volume: None,
                    key: "2.50",
                },
                ..wanted
            },
            Target {
                part: Part::Chapter {
                    volume: Some(0),
                    key: "2.5",
                },
                ..wanted
            },
            Target {
                language: None,
                ..wanted
            },
            Target {
                edition: Some("second"),
                ..wanted
            },
            wanted,
        ];
        assert!(wanted.unique(&rows[..4], |item| *item).is_err());
        let selected = wanted
            .unique(&rows, |item| *item)
            .expect("one exact chapter");
        assert!(std::ptr::eq(selected, &rows[4]));
        assert!(wanted.unique(&[wanted, wanted], |item| *item).is_err());
    }
}
