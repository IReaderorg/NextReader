//! Decode from the original JSON stream. A generic JSON value would silently
//! merge duplicate keys. Stop oversized lists before allocating the full list.
use super::{INVALID, Metadata, MetadataValue, Response};
use serde::de::{Error, MapAccess, SeqAccess, Visitor};
use serde::{Deserialize, Deserializer};
use std::collections::BTreeMap;
use std::marker::PhantomData;

#[derive(Deserialize)]
#[serde(bound(deserialize = "T: Deserialize<'de>"))]
struct Object<T>(#[serde(deserialize_with = "crate::media::object")] T);

pub(super) fn decode(bytes: &[u8]) -> Result<Response, String> {
    #[derive(Deserialize)]
    struct Failure {
        kind: String,
        message: String,
    }

    if let Ok(Object(reply)) = serde_json::from_slice::<Object<Response>>(bytes) {
        return Ok(reply);
    }
    if let Ok(Object(failure)) = serde_json::from_slice::<Object<Failure>>(bytes)
        && failure.kind == "error"
    {
        return Err(crate::runtime::guest_code(&failure.message).into());
    }
    Err(INVALID.into())
}

struct List<T, const N: usize>(PhantomData<T>);

impl<'de, T: Deserialize<'de>, const N: usize> Visitor<'de> for List<T, N> {
    type Value = Vec<T>;

    fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("bounded list")
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
        let mut items = Vec::new();
        while let Some(item) = seq.next_element()? {
            if items.len() == N {
                return Err(A::Error::custom("list limit"));
            }
            items.push(item);
        }
        Ok(items)
    }
}

pub(crate) fn rows<'de, D, T, const N: usize>(d: D) -> Result<Vec<T>, D::Error>
where
    D: Deserializer<'de>,
    T: Deserialize<'de>,
{
    d.deserialize_seq(List::<Object<T>, N>(PhantomData))
        .map(|items| items.into_iter().map(|row| row.0).collect())
}

pub(crate) fn strings<'de, D: Deserializer<'de>>(d: D) -> Result<Vec<String>, D::Error> {
    d.deserialize_seq(List::<String, 64>(PhantomData))
}

pub(super) fn entries<'de, D, V>(d: D) -> Result<BTreeMap<String, V>, D::Error>
where
    D: Deserializer<'de>,
    V: Deserialize<'de>,
{
    struct Entries<V>(PhantomData<V>);
    impl<'de, V: Deserialize<'de>> Visitor<'de> for Entries<V> {
        type Value = BTreeMap<String, V>;

        fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("bounded object")
        }

        fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
            let mut values = BTreeMap::new();
            while let Some((key, value)) = map.next_entry()? {
                if values.len() == 32 || values.insert(key, value).is_some() {
                    return Err(A::Error::custom("invalid map"));
                }
            }
            Ok(values)
        }
    }
    d.deserialize_map(Entries(PhantomData))
}

pub(super) fn metadata<'de, D: Deserializer<'de>>(d: D) -> Result<Metadata, D::Error> {
    entries::<_, Object<MetadataValue>>(d).map(|values| {
        values
            .into_iter()
            .map(|(key, value)| (key, value.0))
            .collect()
    })
}
