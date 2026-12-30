//! Display metadata only. These tags never negotiate an operation or grant
//! access to an origin. The guest's ABI 1 manifest remains unchanged.
use super::{Advertisement, VERSION, tokens};
use crate::repository::is_valid_source_id;
use serde::{
    Deserialize,
    de::{Error as _, MapAccess, Visitor},
};
use std::collections::BTreeMap;

const SECTION: &str = "omnira.types.v1";
const INVALID: &str = "source.metadata_mismatch";

#[derive(Clone, Debug, Deserialize, serde::Serialize)]
#[serde(try_from = "Vec<String>")]
pub struct SourceTypes(Vec<String>);

impl TryFrom<Vec<String>> for SourceTypes {
    type Error = &'static str;

    fn try_from(values: Vec<String>) -> Result<Self, Self::Error> {
        if !tokens(&values) {
            return Err(INVALID);
        }
        Ok(Self(values))
    }
}

impl SourceTypes {
    fn known(values: &[String]) -> Vec<String> {
        let mut tags = Vec::new();
        for value in values {
            let name = match value.as_str() {
                "serial" => "series",
                "novel" | "manga" | "manhwa" | "manhua" | "movie" | "series" | "anime"
                | "audio" => value.as_str(),
                _ => continue,
            };
            if !tags.iter().any(|tag| tag == name) {
                tags.push(name.to_owned());
            }
        }
        tags
    }

    pub fn labels(declared: Option<&Self>, media: Option<&Advertisement>) -> Vec<String> {
        if let Some(tags) = declared {
            return Self::known(&tags.0);
        }
        if let Some(media) = media.filter(|ad| ad.version == VERSION) {
            return Self::known(&media.kinds);
        }
        vec!["novel".into()]
    }
}

/// Parsed from the compiled package, never from a filename, folder, grant
/// or repository URL. Individual variants share bytes but have their own IDs.
#[derive(Default)]
pub struct PackageTypes(BTreeMap<String, SourceTypes>);

// Deserializing straight into a BTreeMap would let a later declaration
// silently replace the first one. Match the catalog's identity rules.
impl<'de> Deserialize<'de> for PackageTypes {
    fn deserialize<D: serde::Deserializer<'de>>(reader: D) -> Result<Self, D::Error> {
        struct Declarations;

        impl<'de> Visitor<'de> for Declarations {
            type Value = PackageTypes;

            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("a bounded map of distinct source IDs to media types")
            }

            fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<Self::Value, M::Error> {
                let mut result = PackageTypes::default();
                while let Some(id) = map.next_key::<String>()? {
                    if result.0.len() >= 32
                        || !is_valid_source_id(&id)
                        || result.0.keys().any(|other| other.eq_ignore_ascii_case(&id))
                    {
                        return Err(M::Error::custom(INVALID));
                    }
                    result.0.insert(id, map.next_value()?);
                }
                if result.0.is_empty() {
                    return Err(M::Error::custom(INVALID));
                }
                Ok(result)
            }
        }
        reader.deserialize_map(Declarations)
    }
}

impl PackageTypes {
    pub fn read(module: &wasmi::Module) -> Result<Self, String> {
        let mut sections = module.custom_sections().filter(|s| s.name() == SECTION);
        let Some(section) = sections.next() else {
            return Ok(Self::default());
        };
        if sections.next().is_some() || section.data().len() > 32 * 1024 {
            return Err(INVALID.into());
        }
        serde_json::from_slice(section.data()).map_err(|_| INVALID.into())
    }

    pub fn for_source(&self, id: &str, media: Option<&Advertisement>) -> Vec<String> {
        SourceTypes::labels(self.0.get(id), media)
    }

    /// Extractors may declare which media they can resolve. There is no
    /// legacy default for an extractor without a package declaration.
    pub(crate) fn for_extractor(&self, id: &str) -> Vec<String> {
        self.0
            .get(id)
            .map(|types| SourceTypes::known(&types.0))
            .unwrap_or_default()
    }
}

#[cfg(test)]
mod tests;
