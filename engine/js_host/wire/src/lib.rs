//! Wire v1. Pure serialization and bounded framing. No interpreter or OS calls.
use serde::{
    Deserialize, Serialize,
    de::{self, DeserializeOwned, SeqAccess, Visitor},
};
use std::{
    collections::BTreeMap,
    fmt,
    io::{self, Read, Write},
};

pub const VERSION: u8 = 1;
pub const MAX_FRAME: usize = 4 << 20;
pub const MAX_OUTBOUND: u64 = 8 << 20;
pub const MAX_INBOUND: u64 = 20 << 20;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Start {
    pub v: u8,
    #[serde(rename = "type")]
    pub kind: String,
    pub id: String,
    pub script: String,
    /// Absence selects LNReader. Reject explicit null instead of downgrading.
    #[serde(
        default,
        rename = "initFunction",
        deserialize_with = "read_initializer"
    )]
    pub init_function: Option<String>,
    #[serde(deserialize_with = "read_origins")]
    pub origins: Vec<String>,
    pub operation: Call,
}

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "lowercase", deny_unknown_fields)]
pub enum Call {
    Search { term: String, page: u32 },
    Popular { page: u32, latest: bool },
    Novel { path: String },
    Chapter { path: String },
}

fn read_initializer<'de, D: serde::Deserializer<'de>>(
    input: D,
) -> Result<Option<String>, D::Error> {
    String::deserialize(input).map(Some)
}

fn read_origins<'de, D: serde::Deserializer<'de>>(input: D) -> Result<Vec<String>, D::Error> {
    struct Origins;
    impl<'de> Visitor<'de> for Origins {
        type Value = Vec<String>;

        fn expecting(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
            formatter.write_str("at most 32 HTTPS origins")
        }

        fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
            let mut origins = Vec::new();
            while let Some(origin) = seq.next_element::<String>()? {
                if origins.len() == 32 || origin.len() > 4096 {
                    return Err(de::Error::custom("origin budget exceeded"));
                }
                origins.push(origin);
            }
            Ok(origins)
        }
    }
    input.deserialize_seq(Origins)
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "lowercase", deny_unknown_fields)]
pub enum Event<Request, Output, RuntimeError> {
    Fetch {
        v: u8,
        serial: u32,
        request: Request,
        #[serde(rename = "maxBytes")]
        max_bytes: usize,
        #[serde(rename = "remainingMs")]
        remaining_ms: u64,
    },
    Result {
        v: u8,
        output: Output,
    },
    Error {
        v: u8,
        error: RuntimeError,
    },
}

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "lowercase", deny_unknown_fields)]
pub enum Reply {
    Response {
        v: u8,
        serial: u32,
        status: u16,
        headers: BTreeMap<String, String>,
        body: String,
    },
    Denied {
        v: u8,
        serial: u32,
    },
    Cancel {
        v: u8,
        serial: u32,
    },
}

pub fn invalid() -> io::Error {
    io::ErrorKind::InvalidData.into()
}

pub fn read_frame(source: &mut impl Read) -> io::Result<Vec<u8>> {
    let mut len = [0; 4];
    source.read_exact(&mut len)?;
    let len = u32::from_be_bytes(len) as usize;
    if !(1..=MAX_FRAME).contains(&len) {
        return Err(invalid());
    }
    let mut payload = vec![0; len];
    source.read_exact(&mut payload)?;
    Ok(payload)
}

pub fn receive<T: DeserializeOwned>(source: &mut impl Read) -> io::Result<T> {
    serde_json::from_slice(&read_frame(source)?).map_err(|_| invalid())
}

pub fn write_frame(destination: &mut impl Write, data: &[u8]) -> io::Result<()> {
    if !(1..=MAX_FRAME).contains(&data.len()) {
        return Err(invalid());
    }
    destination.write_all(&(data.len() as u32).to_be_bytes())?;
    destination.write_all(data)?;
    destination.flush()
}

pub fn send(destination: &mut impl Write, event: impl Serialize) -> io::Result<()> {
    write_frame(destination, &serde_json::to_vec(&event)?)
}
