use super::fixtures::{fields, matches_value};
use crate::author::Result;
use omnira_engine::data::wasm_sources::{self, WasmFilterValue};
use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
use omnira_source_host::protocol::{SourceRequest, SourceResponse};
use omnira_source_host::runtime::{
    CompiledSource, PlaybackAccess, PlaybackContext, PlaybackExchange, PlaybackSession,
    SourceContext, WasmSourceHost,
};
use omnira_source_host::{content, discovery, page, updates};
use serde_json::{Value, json};
use std::time::Instant;

const BAD: &str = "invalid case request. Use ABI 1 fields or a supported version 1 extension";
pub(super) const CATALOG_BUDGET: &str =
    "reader catalog replay exceeded 256 guest calls. Isolate a case with --case NAME";

// The role selects the host entry point and is never sent to the guest.
// A provider may be selected only by the validated offline fixture.
pub(super) enum Resolution {
    Automatic(content::Request),
    PlaybackIndex(content::Request, Vec<(u8, String)>),
    SelectedService {
        request: content::Request,
        slot: u8,
        manifest: String,
        subtitles_only: bool,
    },
    Provider {
        request: content::Request,
        title: Option<String>,
        context: Option<PlaybackContext>,
        approve_cookies: bool,
        exchange: Option<(Box<PlaybackExchange>, bool)>,
    },
}

pub(super) enum Command {
    Basic(SourceRequest),
    Content(content::Request),
    Resolve(Resolution),
    Media(Value),
    Page(Value),
    Discovery(Option<discovery::Query>),
    Updates(updates::Request),
    Preferences,
    Accounts,
    ReaderCatalog(String),
    ReaderFilters(Option<Vec<WasmFilterValue>>),
    ReaderChapter(String),
}

impl Command {
    pub(super) fn parse(value: &Value) -> Result<Self> {
        let version = value["version"].as_u64();
        match value["op"].as_str().ok_or(BAD)? {
            "reader_catalog"
                if version == Some(1) && fields(value, &["op", "version", "book_key"]) =>
            {
                Ok(Self::ReaderCatalog(
                    value["book_key"].as_str().ok_or(BAD)?.to_owned(),
                ))
            }
            "reader_filters"
                if version == Some(1) && fields(value, &["op", "version", "selected"]) =>
            {
                let selected = value
                    .get("selected")
                    .map(|v| serde_json::from_value(v.clone()).map_err(|_| BAD))
                    .transpose()?;
                Ok(Self::ReaderFilters(selected))
            }
            "reader_chapter"
                if version == Some(1) && fields(value, &["op", "version", "chapter_key"]) =>
            {
                let key = value["chapter_key"]
                    .as_str()
                    .filter(|s| !s.trim().is_empty() && s.len() <= 4096)
                    .ok_or(BAD)?;
                Ok(Self::ReaderChapter(key.to_owned()))
            }
            "resolve"
                if matches!(
                    value["role"].as_str(),
                    Some("subtitle_provider" | "stream_provider")
                ) =>
            {
                if version != Some(1)
                    || !fields(
                        value,
                        &["op", "version", "role", "work_key", "slot", "manifest"],
                    )
                {
                    return Err(BAD);
                }
                let slot = value["slot"]
                    .as_u64()
                    .filter(|n| matches!(n, 1 | 2))
                    .ok_or(BAD)? as u8;
                let manifest = value["manifest"]
                    .as_str()
                    .filter(|s| s.len() <= 512)
                    .ok_or(BAD)?;
                let request: content::Request =
                    serde_json::from_value(value.clone()).map_err(|_| BAD)?;
                let target = request
                    .work_key
                    .strip_prefix(&format!("links.v1.svc.{slot}."))
                    .ok_or(BAD)?;
                // The host validates the public coordinates and manifest path.
                // Never let a stream fixture select a subtitle-only invocation.
                let subtitles_only = value["role"] == "subtitle_provider";
                if subtitles_only != target.starts_with("subtitles.")
                    || !subtitles_only && !content::playback_handle(&request.work_key)
                {
                    return Err(BAD);
                }
                Ok(Self::Resolve(Resolution::SelectedService {
                    request,
                    slot,
                    manifest: manifest.into(),
                    subtitles_only,
                }))
            }
            "resolve" if value.get("role").is_some() => {
                if version != Some(1)
                    || value["role"] != "playback_index"
                    || !fields(
                        value,
                        &["op", "version", "role", "work_key", "cursor", "services"],
                    )
                {
                    return Err(
                        "use resolve v1 with role playback_index, work_key and optional cursor and services",
                    );
                }
                let request = serde_json::from_value(value.clone()).map_err(|_| BAD)?;
                // The index receives site names only. These descriptors never
                // enter the case's HTTP grants or synthetic reply allowlist.
                let services: Vec<(u8, String)> = value
                    .get("services")
                    .map(|list| serde_json::from_value(list.clone()).map_err(|_| BAD))
                    .transpose()?
                    .unwrap_or_default();
                if services.len() > 2 {
                    return Err(BAD);
                }
                for (index, (slot, origin)) in services.iter().enumerate() {
                    let url = validate_public_https_url(origin).map_err(|_| BAD)?;
                    if !matches!(slot, 1 | 2)
                        || services[..index].iter().any(|(prior, _)| prior == slot)
                        || NetworkPolicy::reviewable_origin(&url).as_deref() != Ok(origin.as_str())
                    {
                        return Err(BAD);
                    }
                }
                Ok(Self::Resolve(Resolution::PlaybackIndex(request, services)))
            }
            "content" | "resolve"
                if version == Some(1)
                    && fields(
                        value,
                        &[
                            "op",
                            "version",
                            "work_key",
                            "cursor",
                            "part_key",
                            "asset_key",
                        ],
                    ) =>
            {
                let request = serde_json::from_value(value.clone()).map_err(|_| BAD)?;
                Ok(if value["op"] == "resolve" {
                    Self::Resolve(Resolution::Automatic(request))
                } else {
                    Self::Content(request)
                })
            }
            "media"
                if version == Some(1)
                    && fields(value, &["op", "version", "work_key", "media_kind"])
                    && value["work_key"].is_string()
                    && value["media_kind"].is_string() =>
            {
                Ok(Self::Media(value.clone()))
            }
            "page"
                if version == Some(1)
                    && fields(
                        value,
                        &["op", "version", "url", "html", "action", "book_key"],
                    )
                    && ["url", "html", "book_key"]
                        .iter()
                        .all(|key| value[*key].is_string())
                    && matches!(value["action"].as_str(), Some("book_details" | "chapters")) =>
            {
                Ok(Self::Page(value.clone()))
            }
            "discovery" if version == Some(1) => match value["operation"].as_str() {
                Some("schema") if fields(value, &["op", "version", "operation"]) => {
                    Ok(Self::Discovery(None))
                }
                Some("query") if fields(value, &["op", "version", "operation", "query"]) => {
                    let query = serde_json::from_value(value["query"].clone()).map_err(|_| BAD)?;
                    Ok(Self::Discovery(Some(query)))
                }
                _ => Err(BAD),
            },
            "accounts" if version == Some(1) && fields(value, &["op", "version"]) => {
                Ok(Self::Accounts)
            }
            "preferences" if version == Some(1) && fields(value, &["op", "version"]) => {
                Ok(Self::Preferences)
            }
            "updates"
                if version == Some(1)
                    && fields(value, &["op", "version", "book_key", "cursor", "limit"]) =>
            {
                let request = serde_json::from_value(json!({
                    "book_key":value["book_key"],"cursor":value["cursor"],"limit":value["limit"],
                }))
                .map_err(|_| BAD)?;
                Ok(Self::Updates(request))
            }
            _ => {
                let request: SourceRequest =
                    serde_json::from_value(value.clone()).map_err(|_| BAD)?;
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
            Self::Accounts => ("accounts", "accounts"),
            Self::ReaderCatalog(_) => ("reader_catalog", "reader_catalog"),
            Self::ReaderFilters(_) => ("reader_filters", "reader_filters"),
            Self::ReaderChapter(_) => ("reader_chapter", "reader_chapter"),
        }
    }

    pub(super) fn name(&self) -> &'static str {
        self.labels().0
    }

    pub(super) fn response_kind(&self) -> &'static str {
        self.labels().1
    }

    pub(super) fn scoped_grants(&self) -> bool {
        self.provider() || matches!(self, Self::Resolve(Resolution::SelectedService { .. }))
    }

    pub(super) fn provider(&self) -> bool {
        matches!(self, Self::Resolve(Resolution::Provider { .. }))
    }

    pub(super) fn execute(
        &self,
        host: &WasmSourceHost,
        compiled: &CompiledSource,
        source: &str,
        wasm: &[u8],
        ctx: &mut SourceContext,
        remaining_catalog_calls: &mut usize,
    ) -> std::result::Result<Value, String> {
        let result = match self {
            Self::Basic(request) => json!(host.execute_prepared(compiled, request, ctx)?),
            Self::ReaderCatalog(book_key) => {
                reader_catalog(book_key, host, compiled, ctx, remaining_catalog_calls)?
            }
            Self::ReaderFilters(selected) => {
                // Filter metadata is always inspected without a user session.
                let mut isolated = SourceContext::new(NetworkPolicy::strict(Vec::new()));
                let definitions = host
                    .filters(wasm, &mut isolated)
                    .map_err(|_| "source.invalid")?;
                let (filters, selected) =
                    wasm_sources::reader_filters(definitions, selected.clone())?;
                json!({"kind":"reader_filters", "version":1, "filters":filters, "selected":selected})
            }
            Self::ReaderChapter(key) => {
                let request = SourceRequest::ChapterContent {
                    chapter_key: key.clone(),
                };
                let SourceResponse::ChapterContent { pages } =
                    host.execute_prepared(compiled, &request, ctx)?
                else {
                    return Err("source.invalid_response".into());
                };
                let (text, images) = wasm_sources::reader_chapter(pages, &ctx.policy)?;
                json!({"kind":"reader_chapter", "version":1, "text":text, "images":images})
            }
            Self::Content(request) => json!(host.content(wasm, request, ctx)?),
            Self::Resolve(Resolution::Automatic(request)) => {
                json!(host.resolve_content(wasm, request, ctx)?)
            }
            Self::Resolve(Resolution::PlaybackIndex(request, services)) => {
                if services.is_empty() {
                    json!(host.resolve_playback_index(wasm, request, ctx)?)
                } else {
                    let names: Vec<_> = services
                        .iter()
                        .map(|(slot, origin)| (*slot, origin.as_str()))
                        .collect();
                    json!(host.resolve_playback_service(
                        wasm,
                        request,
                        ctx,
                        PlaybackAccess::Index(&names)
                    )?)
                }
            }
            Self::Resolve(Resolution::Provider {
                request,
                title,
                context: Some(options),
                approve_cookies,
                exchange,
            }) => {
                let [origin] = ctx.policy.approved_origins.as_slice() else {
                    return Err("source.permission".into());
                };
                let mut session = PlaybackSession::new(
                    source,
                    compiled.sha256(),
                    &request.work_key,
                    origin,
                    options.clone(),
                    if *approve_cookies {
                        Some(std::sync::Arc::new(|| true))
                    } else {
                        None
                    },
                )?;
                if let Some((paths, approved)) = exchange {
                    let allow = *approved;
                    session = session
                        .with_exchange((**paths).clone(), std::sync::Arc::new(move || allow))?;
                }
                json!(host.resolve_playback_provider(
                    wasm,
                    request,
                    ctx,
                    title.as_deref(),
                    &session
                )?)
            }
            Self::Resolve(Resolution::SelectedService {
                request,
                slot,
                manifest,
                ..
            }) => {
                json!(host.resolve_playback_service(
                    wasm,
                    request,
                    ctx,
                    PlaybackAccess::Selected {
                        slot: *slot,
                        manifest
                    },
                )?)
            }
            Self::Resolve(Resolution::Provider {
                request,
                title,
                context: None,
                approve_cookies: false,
                exchange: None,
            }) => {
                json!(host.resolve_playback_service(
                    wasm,
                    request,
                    ctx,
                    PlaybackAccess::Provider {
                        title: title.as_deref()
                    },
                )?)
            }
            Self::Resolve(Resolution::Provider { .. }) => return Err("source.permission".into()),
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
            Self::Accounts => {
                let accounts = host.accounts(wasm, ctx)?;
                json!({"kind":"accounts", "version":1, "accounts":accounts})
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
                    let discovery::Response::Page(page) = host.discovery(wasm, &request, ctx)?
                    else {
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

fn reader_catalog(
    key: &str,
    host: &WasmSourceHost,
    compiled: &CompiledSource,
    ctx: &mut SourceContext,
    remaining: &mut usize,
) -> std::result::Result<Value, String> {
    let started = Instant::now();
    let budget = ctx.limits.deadline;
    let mut pages = 0usize;
    // Every page shares the same guest settings, synthetic responses and
    // wall-clock budget. The engine owns pagination and deduplication.
    let catalog = wasm_sources::reader_catalog(key, |request| {
        *remaining = remaining.checked_sub(1).ok_or(CATALOG_BUDGET)?;
        ctx.limits.deadline = budget
            .checked_sub(started.elapsed())
            .filter(|time| !time.is_zero())
            .ok_or("source.timeout")?;
        if matches!(request, SourceRequest::Chapters { .. }) {
            pages += 1;
        }
        host.execute_prepared(compiled, &request, ctx)
    })?;
    Ok(json!({
        "kind":"reader_catalog","version":1,"info":catalog.info,
        "publicationStatus":catalog.publication_status,"pageCount":pages,
        "chapterCount":catalog.chapters.len(),"chapters":catalog.chapters,
    }))
}
