//! Optional source.discovery v1. The schema is always read without a session.
//! A query uses identifiers declared by the same guest and an approved context.
mod validation;
pub(crate) use validation::retain_cover;

use crate::{
    content::{rows, strings},
    media::object,
    policy::NetworkPolicy,
};
use serde::{Deserialize, Serialize};

pub const ID: &str = "source.discovery";
pub const VERSION: u32 = 1;
pub(crate) const MAX_REPLY_BYTES: usize = 1024 * 1024;
const INVALID: &str = "source.invalid_response";
const INPUT: &str = "source.invalid";
const LIMIT: &str = "source.limit";
const DENIED: &str = "source.permission";

#[derive(Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Query {
    pub section: String,
    pub query: Option<String>,
    pub book_url: Option<String>,
    pub target: Option<String>,
    #[serde(default, deserialize_with = "strings")]
    pub include: Vec<String>,
    #[serde(default, deserialize_with = "strings")]
    pub exclude: Vec<String>,
    pub sort: Option<String>,
    pub variant: Option<String>,
    pub preferred_edition: Option<String>,
    pub cursor: Option<String>,
}

impl Query {
    pub fn validate(&self, schema: &Schema, policy: &NetworkPolicy) -> Result<(), String> {
        validation::schema(schema)?;
        validation::query(schema, self, policy)
    }
}

/// The host retains the schema for validation. Never echo it or a capability
/// grant back to the guest as caller-controlled input.
pub struct Request {
    pub operation: String,
    query: Option<Query>,
    schema: Option<Schema>,
}

impl Request {
    pub fn schema() -> Self {
        Self {
            operation: "schema".into(),
            query: None,
            schema: None,
        }
    }

    pub fn query(schema: Schema, query: Query, policy: &NetworkPolicy) -> Result<Self, String> {
        query.validate(&schema, policy)?;
        Ok(Self {
            operation: "query".into(),
            query: Some(query),
            schema: Some(schema),
        })
    }

    pub fn is_suggestion(&self) -> bool {
        self.schema
            .as_ref()
            .zip(self.query.as_ref())
            .is_some_and(|(schema, q)| {
                schema
                    .sections
                    .iter()
                    .any(|s| s.key == q.section && s.kind == "suggest")
            })
    }

    /// The caller constructing a request and the runtime invoking it can
    /// hold different policies. Check the actual session before disclosure.
    pub(crate) fn validate(&self, policy: &NetworkPolicy) -> Result<(), String> {
        match (&self.schema, &self.query) {
            (Some(schema), Some(query)) => validation::query(schema, query, policy),
            (None, None) => Ok(()),
            _ => Err(INPUT.into()),
        }
    }
}

#[derive(Serialize)]
pub(crate) struct Command<'a> {
    op: &'static str,
    version: u32,
    operation: &'a str,
    #[serde(skip_serializing_if = "Option::is_none")]
    query: Option<&'a Query>,
}

pub(crate) fn command(request: &Request) -> Result<Command<'_>, String> {
    match (request.operation.as_str(), &request.query, &request.schema) {
        ("schema", None, None) | ("query", Some(_), Some(_)) => (),
        _ => return Err(INPUT.into()),
    }
    Ok(Command {
        op: "discovery",
        version: VERSION,
        operation: &request.operation,
        query: request.query.as_ref(),
    })
}

#[derive(serde::Serialize, Clone, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Choice {
    pub key: String,
    pub kind: String,
    pub label: String,
}

#[derive(serde::Serialize, Clone, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Schema {
    #[serde(deserialize_with = "rows::<_, _, 32>")]
    pub sections: Vec<Choice>,
    #[serde(default, deserialize_with = "rows::<_, _, 128>")]
    pub facets: Vec<Choice>,
    #[serde(default, deserialize_with = "rows::<_, _, 32>")]
    pub sorts: Vec<Choice>,
    #[serde(default, deserialize_with = "rows::<_, _, 32>")]
    pub variants: Vec<Choice>,
    #[serde(default, deserialize_with = "rows::<_, _, 32>")]
    pub editions: Vec<Choice>,
}

#[derive(serde::Serialize, Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Relation {
    Adaptation,
    Sequel,
    Prequel,
    SpinOff,
    AlternateVersion,
    Translation,
    SideStory,
    Remake,
    Original,
    Franchise,
}

impl Relation {
    pub fn code(self) -> &'static str {
        match self {
            Self::Adaptation => "adaptation",
            Self::Sequel => "sequel",
            Self::Prequel => "prequel",
            Self::SpinOff => "spinOff",
            Self::AlternateVersion => "alternateVersion",
            Self::Translation => "translation",
            Self::SideStory => "sideStory",
            Self::Remake => "remake",
            Self::Original => "original",
            Self::Franchise => "franchise",
        }
    }
}

#[derive(serde::Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Evidence {
    Publisher,
    SourceCatalog,
}

#[derive(serde::Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EpisodeMapping {
    pub episode_key: String,
    pub evidence: Evidence,
}

#[derive(serde::Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Item {
    pub key: String,
    pub kind: String,
    pub title: String,
    pub author: Option<String>,
    pub book_url: String,
    pub cover_url: Option<String>,
    pub chapter_url: Option<String>,
    #[serde(default, deserialize_with = "optional_object")]
    pub mapping: Option<EpisodeMapping>,
    pub relation: Option<Relation>,
    pub edition: Option<String>,
    pub summary: Option<String>,
    pub release_at_ms: Option<i64>,
    pub position: Option<u32>,
}

#[derive(serde::Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Action {
    pub section: String,
    pub label: String,
    pub target: Option<String>,
    pub book_url: Option<String>,
}

#[derive(serde::Serialize, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Page {
    #[serde(default, deserialize_with = "rows::<_, _, 128>")]
    pub items: Vec<Item>,
    #[serde(default, deserialize_with = "strings")]
    pub suggestions: Vec<String>,
    #[serde(default, deserialize_with = "rows::<_, _, 32>")]
    pub actions: Vec<Action>,
    pub next_cursor: Option<String>,
}

pub enum Response {
    Schema(Schema),
    Page(Page),
}

fn optional_object<'de, T: Deserialize<'de>, D: serde::Deserializer<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    object(d).map(Some)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Reply {
    kind: String,
    version: Option<u32>,
    #[serde(default, deserialize_with = "optional_object")]
    schema: Option<Schema>,
    #[serde(default, deserialize_with = "optional_object")]
    page: Option<Page>,
    message: Option<String>,
}

pub(crate) fn checked_response(
    bytes: &[u8],
    request: &Request,
    policy: &NetworkPolicy,
    optional_covers: bool,
) -> Result<Response, String> {
    if bytes.len() > MAX_REPLY_BYTES {
        return Err(LIMIT.into());
    }
    #[derive(Deserialize)]
    struct Object(#[serde(deserialize_with = "object")] Reply);
    let Object(reply) = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    if reply.kind == "error" {
        let message = reply.message.as_deref().ok_or(INVALID)?;
        return Err(match message {
            "source.network" => "source.network".into(),
            _ if request.operation == "query" => crate::runtime::guest_error(message, policy),
            _ => crate::runtime::guest_code(message).into(),
        });
    }
    if reply.kind != "discovery" || reply.version != Some(VERSION) || reply.message.is_some() {
        return Err(INVALID.into());
    }
    match (reply.schema, reply.page, &request.schema, &request.query) {
        (Some(schema), None, None, None) => {
            validation::schema(&schema)?;
            Ok(Response::Schema(schema))
        }
        (None, Some(mut page), Some(schema), Some(query)) => {
            validation::query(schema, query, policy)?;
            validation::page(&mut page, schema, query, policy, optional_covers)?;
            Ok(Response::Page(page))
        }
        _ => Err(INVALID.into()),
    }
}
