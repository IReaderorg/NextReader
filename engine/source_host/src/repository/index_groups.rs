//! Optional one-level catalog discovery. This layer verifies a parent's
//! byte pins. The caller still reviews each release catalog and its trust.
use super::{MAX_INDEX_BYTES, is_valid_sha256, sha256_hex, validate_public_https_url};
use serde::{
    Deserialize, Deserializer,
    de::{DeserializeSeed, Error, MapAccess, SeqAccess, Visitor, value::MapAccessDeserializer},
};
use std::fmt;

pub const MAX_CHILDREN: usize = 3;
const MAX_DIRECTORY: usize = 64;
const INVALID: &str = "repository.invalid";
const LIMIT: &str = "repository.limit";
const INTEGRITY: &str = "repository.integrity";

#[derive(Clone, Debug, Eq, PartialEq, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct IndexGroup {
    pub path: String,
    pub sha256: String,
    pub size: usize,
}

fn index_name(name: &str) -> bool {
    matches!(name, "index.json" | "index.min.json")
}

impl IndexGroup {
    fn directory(&self) -> Result<&str, &'static str> {
        let (dir, name) = self.path.split_once('/').ok_or(INVALID)?;
        if dir.len() > MAX_DIRECTORY || self.size > MAX_INDEX_BYTES {
            return Err(LIMIT);
        }
        if !index_name(name)
            || !dir
                .as_bytes()
                .first()
                .is_some_and(u8::is_ascii_alphanumeric)
            || !dir
                .bytes()
                .all(|b| matches!(b, b'a'..=b'z' | b'0'..=b'9' | b'_' | b'-'))
            || !is_valid_sha256(&self.sha256)
            || self.size == 0
        {
            return Err(INVALID);
        }
        Ok(dir)
    }

    /// Resolve only below the literal approved directory. A URL parser may
    /// silently canonicalize dot segments, empty credentials or backslashes.
    pub fn url(&self, parent: &str) -> Result<String, String> {
        self.directory()?;
        let base = validate_public_https_url(parent).map_err(|_| INVALID)?;
        if base.as_str() != parent || base.query().is_some() || parent.contains(['%', '\\']) {
            return Err(INVALID.into());
        }
        // Avoid search-domain expansion and alternative spellings of a
        // host. Public IP literals already passed the shared address policy.
        if let Some(domain) = base.domain()
            && (!domain.contains('.')
                || domain.len() > 253
                || domain.split('.').any(|label| {
                    !(1..=63).contains(&label.len())
                        || label.starts_with('-')
                        || label.ends_with('-')
                        || !label
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                }))
        {
            return Err(INVALID.into());
        }
        let mut segments = base.path_segments().ok_or(INVALID)?;
        if !segments.next_back().is_some_and(index_name)
            || !segments.all(|part| {
                !part.is_empty()
                    && !matches!(part, "." | "..")
                    && part.bytes().all(|b| {
                        b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~')
                    })
            })
        {
            return Err(INVALID.into());
        }
        let (directory, _) = parent.rsplit_once('/').ok_or(INVALID)?;
        let child = format!("{directory}/{}", self.path);
        let url = validate_public_https_url(&child).map_err(|_| INVALID)?;
        if url.as_str() != child || url.origin() != base.origin() {
            return Err(INVALID.into());
        }
        Ok(child)
    }

    /// Verify the bytes as received, before parsing untrusted child JSON.
    pub fn check(&self, bytes: &[u8]) -> Result<(), String> {
        self.directory()?;
        if bytes.len() > MAX_INDEX_BYTES {
            return Err(LIMIT.into());
        }
        if bytes.len() != self.size || sha256_hex(bytes) != self.sha256 {
            return Err(INTEGRITY.into());
        }
        document(bytes, false).map(|_| ())
    }
}

/// Only an absent field represents a legacy catalog. A present declaration
/// must be nonempty, including when the parent has no releases of its own.
pub fn declared(raw: &[u8]) -> Result<Vec<IndexGroup>, String> {
    document(raw, true)
}

fn document(raw: &[u8], root: bool) -> Result<Vec<IndexGroup>, String> {
    if raw.is_empty() || raw.len() > MAX_INDEX_BYTES {
        return Err(LIMIT.into());
    }
    let mut decoder = serde_json::Deserializer::from_slice(raw);
    let mut state = State::default();
    let result = decoder.deserialize_map(Scan {
        state: &mut state,
        scope: if root { Scope::Root } else { Scope::Other },
    });
    if let Some(code) = state.error {
        return Err(code.into());
    }
    result.and_then(|()| decoder.end()).map_err(|_| INVALID)?;
    Ok(state.groups)
}

// Stream unrelated catalog fields without materializing source or release
// arrays. Keep serde_json's depth guard and reject declarations hidden in
// another object. Map-only decoding also rejects positional descriptor arrays.
#[derive(Default)]
struct State {
    groups: Vec<IndexGroup>,
    error: Option<&'static str>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Scope {
    Root,
    Groups,
    Descriptor,
    Other,
}

struct Scan<'a> {
    state: &'a mut State,
    scope: Scope,
}

impl<'de> DeserializeSeed<'de> for Scan<'_> {
    type Value = ();

    fn deserialize<D: Deserializer<'de>>(self, decoder: D) -> Result<(), D::Error> {
        match self.scope {
            Scope::Groups => decoder.deserialize_seq(self),
            Scope::Descriptor => {
                if self.state.groups.len() == MAX_CHILDREN {
                    self.state.error = Some(LIMIT);
                    return Err(D::Error::custom(LIMIT));
                }
                decoder.deserialize_map(self)
            }
            Scope::Other | Scope::Root => decoder.deserialize_any(self),
        }
    }
}

impl<'de> Visitor<'de> for Scan<'_> {
    type Value = ();

    fn expecting(&self, out: &mut fmt::Formatter<'_>) -> fmt::Result {
        out.write_str("catalog metadata")
    }

    fn visit_map<M: MapAccess<'de>>(self, mut map: M) -> Result<(), M::Error> {
        if self.scope == Scope::Descriptor {
            let group = IndexGroup::deserialize(MapAccessDeserializer::new(map))?;
            let dir = group.directory().map_err(|code| {
                self.state.error = Some(code);
                M::Error::custom(code)
            })?;
            if self.state.groups.iter().any(|other| {
                other
                    .path
                    .split_once('/')
                    .is_some_and(|(name, _)| name == dir)
            }) {
                return Err(M::Error::custom(INVALID));
            }
            self.state.groups.push(group);
            return Ok(());
        }
        while let Some(key) = map.next_key::<String>()? {
            let scope = if key == "source_indexes" {
                if self.scope != Scope::Root || !self.state.groups.is_empty() {
                    return Err(M::Error::custom(INVALID));
                }
                Scope::Groups
            } else {
                Scope::Other
            };
            map.next_value_seed(Scan {
                state: self.state,
                scope,
            })?;
        }
        Ok(())
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut rows: A) -> Result<(), A::Error> {
        let scope = if self.scope == Scope::Groups {
            Scope::Descriptor
        } else {
            Scope::Other
        };
        while rows
            .next_element_seed(Scan {
                state: self.state,
                scope,
            })?
            .is_some()
        {}
        if self.scope == Scope::Groups && self.state.groups.is_empty() {
            return Err(A::Error::custom(INVALID));
        }
        Ok(())
    }

    fn visit_unit<E>(self) -> Result<(), E> {
        Ok(())
    }
    fn visit_bool<E>(self, _: bool) -> Result<(), E> {
        Ok(())
    }
    fn visit_i64<E>(self, _: i64) -> Result<(), E> {
        Ok(())
    }
    fn visit_u64<E>(self, _: u64) -> Result<(), E> {
        Ok(())
    }
    fn visit_f64<E>(self, _: f64) -> Result<(), E> {
        Ok(())
    }
    fn visit_str<E>(self, _: &str) -> Result<(), E> {
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    const LEAF: &[u8] = br#"{"repo_version":1,"sources":[]}"#;

    fn descriptor(path: &str) -> Value {
        json!({"path": path, "sha256": sha256_hex(LEAF), "size": LEAF.len()})
    }

    fn parse(rows: Value) -> Result<Vec<IndexGroup>, String> {
        let raw = json!({"repo_version":1, "sources":[], "source_indexes":rows});
        declared(&serde_json::to_vec(&raw).expect("fixture JSON"))
    }

    fn group() -> IndexGroup {
        IndexGroup {
            path: "a_2/index.min.json".into(),
            sha256: sha256_hex(LEAF),
            size: LEAF.len(),
        }
    }

    #[test]
    fn legacy_and_split_roots_have_distinct_declarations() {
        assert!(declared(LEAF).expect("legacy catalog").is_empty());
        let legacy =
            br#"{"sources":[{"id":"example","version":1,"nsfw":false}],"extra":[null,-1,1.5]}"#;
        assert_eq!(declared(legacy), Ok(Vec::new()));
        let groups = parse(json!([
            descriptor("a_2/index.min.json"),
            descriptor("b-3/index.json"),
            descriptor("0/index.json"),
        ]))
        .expect("three ordered groups");
        assert_eq!(groups.len(), MAX_CHILDREN);
        assert_eq!(groups[0], group());
        assert_eq!(groups[1].path, "b-3/index.json");
        assert_eq!(groups[2].path, "0/index.json");
        assert_eq!(
            groups[0].url("https://catalog.example/owner/repo/v1.2/index.json"),
            Ok("https://catalog.example/owner/repo/v1.2/a_2/index.min.json".into())
        );
        assert_eq!(
            groups[1].url("https://catalog.example/index.min.json"),
            Ok("https://catalog.example/b-3/index.json".into())
        );
        groups[0].check(LEAF).expect("exact child bytes");
    }

    #[test]
    fn malformed_or_ambiguous_metadata_is_never_a_legacy_index() {
        for raw in [
            "null",
            "[]",
            "false",
            "{}{}",
            "{\"sources\":[}",
            r#"{"source_indexes":null}"#,
            r#"{"source_indexes":[]}"#,
            r#"{"source_indexes":{}}"#,
            r#"{"source_indexes":[{}]}"#,
            r#"{"sources":[{"source_indexes":[]}]}"#,
        ] {
            assert_eq!(declared(raw.as_bytes()), Err(INVALID.into()), "{raw}");
        }
        let row = descriptor("a/index.json");
        let repeated = format!(r#"{{"source_indexes":[{row}],"source\u005findexes":[{row}]}}"#);
        assert_eq!(declared(repeated.as_bytes()), Err(INVALID.into()));
        let duplicate = format!(
            r#"{{"source_indexes":[{{"size":3,{}]}}"#,
            &row.to_string()[1..]
        );
        assert_eq!(declared(duplicate.as_bytes()), Err(INVALID.into()));
        assert_eq!(
            parse(json!([[row["path"], row["sha256"], row["size"]]])),
            Err(INVALID.into())
        );
        for (field, bad) in [
            ("size", json!(0)),
            ("size", json!(-1)),
            ("size", json!(2.0)),
            ("size", json!("12")),
            ("path", Value::Null),
            ("sha256", json!("abcd")),
            ("sha256", json!("A".repeat(64))),
            ("sha256", json!("z".repeat(64))),
            ("source_indexes", json!([])),
            ("url", json!("https://other.example/index.json")),
        ] {
            let mut broken = row.clone();
            broken[field] = bad;
            assert_eq!(parse(json!([broken])), Err(INVALID.into()), "{field}");
        }
    }

    #[test]
    fn bounds_and_directory_identity_apply_before_discovery() {
        let row = descriptor("child/index.json");
        assert_eq!(parse(json!([row, row])), Err(INVALID.into()));
        assert_eq!(
            parse(json!([row, descriptor("child/index.min.json")])),
            Err(INVALID.into())
        );
        assert_eq!(
            parse(json!([
                row,
                descriptor("b/index.json"),
                descriptor("c/index.json"),
                descriptor("d/index.json")
            ])),
            Err(LIMIT.into())
        );
        let mut large = row;
        large["size"] = json!(MAX_INDEX_BYTES + 1);
        assert_eq!(parse(json!([large])), Err(LIMIT.into()));
        assert_eq!(
            declared(&vec![b' '; MAX_INDEX_BYTES + 1]),
            Err(LIMIT.into())
        );
        assert!(
            parse(json!([descriptor(&format!(
                "{}/index.json",
                "a".repeat(MAX_DIRECTORY + 1)
            ))]))
            .is_err()
        );
    }

    #[test]
    fn exact_limits_are_inclusive_and_nested_metadata_is_bounded() {
        let directory = "x".repeat(MAX_DIRECTORY);
        let mut last = descriptor(&format!("{directory}/index.min.json"));
        last["size"] = json!(MAX_INDEX_BYTES);
        let mut padded = LEAF.to_vec();
        padded.resize(MAX_INDEX_BYTES, b' ');
        last["sha256"] = json!(sha256_hex(&padded));
        let groups = parse(json!([last])).expect("largest valid descriptor");
        groups[0].check(&padded).expect("exact payload bound");
        assert!(declared(&padded).expect("exact root bound").is_empty());

        let nested = format!(r#"{{"extra":{}0{}}}"#, "[".repeat(512), "]".repeat(512));
        assert_eq!(declared(nested.as_bytes()), Err(INVALID.into()));
        assert_eq!(declared(b"{\"extra\":\"\xff\"}"), Err(INVALID.into()));
    }

    #[test]
    fn paths_are_one_canonical_segment_even_for_manually_constructed_groups() {
        let parent = "https://catalog.example/repo/index.json";
        for path in [
            "index.json",
            "a/b/index.json",
            "/a/index.json",
            "../index.json",
            "./index.json",
            "a.b/index.json",
            "A/index.json",
            "_a/index.json",
            "-a/index.json",
            "a%2fb/index.json",
            "a\\index.json",
            "ß/index.json",
            "a//index.json",
            "a/index.json?x",
            "a/index.json#x",
            "a/index.js",
            "https://other.example/index.json",
            "//other.example/index.json",
        ] {
            assert!(parse(json!([descriptor(path)])).is_err(), "{path}");
            let manual = IndexGroup {
                path: path.into(),
                ..group()
            };
            assert_eq!(manual.url(parent), Err(INVALID.into()), "{path}");
        }
    }

    #[test]
    fn parent_must_already_be_a_clean_public_index() {
        for parent in [
            "https://catalog/index.json",
            "https://catalog.example./index.json",
            "https://catalog..example/index.json",
            "https://-catalog.example/index.json",
            "http://catalog.example/index.json",
            "https://localhost/index.json",
            "https://127.0.0.1/index.json",
            "https://[::1]/index.json",
            "https://catalog.example/private/../index.json",
            "https://catalog.example//index.json",
            "https://catalog.example/%2e/index.json",
            "https://catalog.example/x%2Fy/index.json",
            "https://catalog.example/dir\\index.json",
            "https://catalog.example/repo.json",
            "https://catalog.example/index.json?",
            "https://catalog.example/index.json#",
            "https://user@catalog.example/index.json",
            "https://@catalog.example/index.json",
            " https://catalog.example/index.json",
            "https://catalog.example/index.json\n",
        ] {
            assert_eq!(group().url(parent), Err(INVALID.into()), "{parent:?}");
        }
    }

    #[test]
    fn pin_size_and_leaf_shape_are_independent_requirements() {
        let mut altered = LEAF.to_vec();
        altered[0] = b'[';
        assert_eq!(group().check(&altered), Err(INTEGRITY.into()));
        assert_eq!(group().check(&LEAF[1..]), Err(INTEGRITY.into()));
        assert_eq!(
            group().check(&vec![0; MAX_INDEX_BYTES + 1]),
            Err(LIMIT.into())
        );
        let nested = json!({"source_indexes":[descriptor("child/index.json")]}).to_string();
        for body in [
            nested.as_bytes(),
            b"[]",
            b"{",
            br#"{"source_indexes":null}"#,
        ] {
            let matching = IndexGroup {
                size: body.len(),
                sha256: sha256_hex(body),
                ..group()
            };
            assert_eq!(matching.check(body), Err(INVALID.into()));
        }
    }
}
