use super::fixtures::{fields, matches_value};
use crate::author::Result;
use nextreader_source_host::protocol::SourceRequest;
use nextreader_source_host::runtime::{CompiledSource, SourceContext, WasmSourceHost};
use nextreader_source_host::{content, discovery, page, updates};
use serde_json::{Value, json};

const BAD: &str = "invalid case request. Use ABI 1 fields or a supported version 1 extension";

pub(super) enum Command {
    Basic(SourceRequest),
    Content(content::Request),
    Resolve(content::Request),
    Media(Value),
    Page(Value),
    Discovery(Option<discovery::Query>),
    Updates(updates::Request),
    Preferences,
}

impl Command {
    pub(super) fn parse(value: &Value) -> Result<Self> {
        let version = value["version"].as_u64();
        match value["op"].as_str().ok_or(BAD)? {
            "content" | "resolve" if version == Some(1) && fields(value, &[
                "op", "version", "work_key", "cursor", "part_key", "asset_key",
            ]) => {
                let request = serde_json::from_value(value.clone()).map_err(|_| BAD)?;
                Ok(if value["op"] == "resolve" { Self::Resolve(request) } else { Self::Content(request) })
            }
            "media" if version == Some(1)
                && fields(value, &["op", "version", "work_key", "media_kind"])
                && value["work_key"].is_string() && value["media_kind"].is_string() => {
                Ok(Self::Media(value.clone()))
            }
            "page" if version == Some(1)
                && fields(value, &["op", "version", "url", "html", "action", "book_key"])
                && ["url", "html", "book_key"].iter().all(|key| value[*key].is_string())
                && matches!(value["action"].as_str(), Some("book_details" | "chapters")) => {
                Ok(Self::Page(value.clone()))
            }
            "discovery" if version == Some(1) => match value["operation"].as_str() {
                Some("schema") if fields(value, &["op", "version", "operation"]) => Ok(Self::Discovery(None)),
                Some("query") if fields(value, &["op", "version", "operation", "query"]) => {
                    let query = serde_json::from_value(value["query"].clone()).map_err(|_| BAD)?;
                    Ok(Self::Discovery(Some(query)))
                }
                _ => Err(BAD),
            },
            "preferences" if version == Some(1) && fields(value, &["op", "version"]) => Ok(Self::Preferences),
            "updates" if version == Some(1) && fields(value, &["op", "version", "book_key", "cursor", "limit"]) => {
                let request = serde_json::from_value(json!({
                    "book_key":value["book_key"],"cursor":value["cursor"],"limit":value["limit"],
                })).map_err(|_| BAD)?;
                Ok(Self::Updates(request))
            }
            _ => {
                let request: SourceRequest = serde_json::from_value(value.clone()).map_err(|_| BAD)?;
                if !matches_value(value, &json!(request)) {
                    return Err(BAD);
                }
                Ok(Self::Basic(request))
            }
        }
    }

    fn labels(&self) -> (&'static str, &'static str) {
        use SourceRequest::*;
        match self {
            Self::Basic(Manifest) => ("manifest", "manifest"),
            Self::Basic(Listings) => ("listings", "listings"),
            Self::Basic(Filters) => ("filters", "filters"),
            Self::Basic(BookList { .. }) => ("book_list", "book_page"),
            Self::Basic(Search { .. }) => ("search", "book_page"),
            Self::Basic(BookDetails { .. }) => ("book_details", "book_details"),
            Self::Basic(Chapters { .. }) => ("chapters", "chapter_page"),
            Self::Basic(ChapterContent { .. }) => ("chapter_content", "chapter_content"),
            Self::Content(_) => ("content", "content"),
            Self::Resolve(_) => ("resolve", "content"),
            Self::Media(_) => ("media", "media"),
            Self::Page(value) if value["action"] == "chapters" => ("page", "chapter_page"),
            Self::Page(_) => ("page", "book_details"),
            Self::Discovery(_) => ("discovery", "discovery"),
            Self::Updates(_) => ("updates", "updates"),
            Self::Preferences => ("preferences", "preferences"),
        }
    }

    pub(super) fn name(&self) -> &'static str {
        self.labels().0
    }

    pub(super) fn response_kind(&self) -> &'static str {
        self.labels().1
    }

    pub(super) fn execute(
        &self,
        host: &WasmSourceHost,
        compiled: &CompiledSource,
        wasm: &[u8],
        ctx: &mut SourceContext,
    ) -> std::result::Result<Value, String> {
        let result = match self {
            Self::Basic(request) => json!(host.execute_prepared(compiled, request, ctx)?),
            Self::Content(request) => json!(host.content(wasm, request, ctx)?),
            Self::Resolve(request) => json!(host.resolve_content(wasm, request, ctx)?),
            Self::Updates(request) => {
                let changes = host.updates(wasm, request, ctx)?;
                json!({
                    "kind":"updates","version":updates::VERSION,"cursor":changes.cursor,
                    "chapters":changes.chapters,"has_more":changes.has_more,
                })
            }
            Self::Media(value) => {
                let request = serde_json::from_value(value.clone()).map_err(|_| BAD)?;
                json!(host.media(wasm, &request, ctx)?)
            }
            Self::Page(value) => {
                let key = value["book_key"].as_str().ok_or(BAD)?;
                let action = serde_json::from_value(value["action"].clone()).map_err(|_| BAD)?;
                let (document, _) = page::Document::review_plain(
                    value["url"].as_str().ok_or(BAD)?,
                    value["html"].as_str().ok_or(BAD)?,
                )?;
                json!(host.parse_book_page(wasm, key, &document, action, ctx)?)
            }
            Self::Preferences => {
                let schema = host.preferences(wasm, ctx)?.ok_or("source.unsupported")?;
                json!({"kind":"preferences", "version":schema.version, "items":schema.items})
            }
            Self::Discovery(query) => {
                // A fixture cannot inject or replace the guest's advertised schema.
                let response = host.discovery(wasm, &discovery::Request::schema(), ctx)?;
                let discovery::Response::Schema(schema) = response else {
                    return Err("source.invalid_response".into());
                };
                if let Some(query) = query {
                    let request = discovery::Request::query(schema, query.clone(), &ctx.policy)?;
                    let discovery::Response::Page(page) = host.discovery(wasm, &request, ctx)? else {
                        return Err("source.invalid_response".into());
                    };
                    json!({"kind":"discovery","version":discovery::VERSION,"page":page})
                } else {
                    json!({"kind":"discovery","version":discovery::VERSION,"schema":schema})
                }
            }
        };
        Ok(result)
    }
}
