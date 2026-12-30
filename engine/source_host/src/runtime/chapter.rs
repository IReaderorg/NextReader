//! Read one explicit, sanitized chapter through an existing ABI 1 parser.
//! This is not a verification response. No persistent HTTP context participates.
use super::{NetworkPolicy, SourceContext, WasmSourceHost};
use crate::page::Document;
use omnira_source_sdk::protocol::{ChapterPageContent, HostHttpResponse};
use std::sync::{Arc, Mutex};

pub(super) struct Capture(Mutex<Option<HostHttpResponse>>);

impl Capture {
    pub(super) fn read(
        &self,
        url: &str,
        policy: &NetworkPolicy,
    ) -> Result<HostHttpResponse, String> {
        policy
            .validate_cached_response(url, url)
            .map_err(|_| "source.permission")?;
        let mut page = self.0.lock().map_err(|_| "source.conflict")?;
        if !page
            .as_ref()
            .is_some_and(|response| response.final_url == url)
        {
            return Err("source.permission".into());
        }
        page.take().ok_or_else(|| "source.conflict".into())
    }
}

impl WasmSourceHost {
    /// Execute only ChapterContent. Manifest inspection runs with no origins.
    /// A fresh context with no IO budget prevents a second URL, network
    /// fallback, interactive handoff or any persistent cache or cookie writes.
    pub fn parse_chapter_page(
        &self,
        wasm: &[u8],
        document: Document,
        policy: NetworkPolicy,
    ) -> Result<Vec<ChapterPageContent>, String> {
        let response = document.into_chapter();
        let key = response.final_url.clone();
        policy
            .validate_cached_response(&key, &key)
            .map_err(|_| "source.permission")?;
        let mut ctx = SourceContext::new(policy);
        let (digest, module) = self.compile_cached(wasm)?;
        let contract = self.http_contract(&module, Some(&digest), &ctx)?;
        if contract.enabled || contract.isolated_browser || contract.extractor_only {
            return Err("source.unsupported".into());
        }
        let capture = Arc::new(Capture(Mutex::new(Some(response))));
        let mut parser = self.clone();
        parser.chapter_page = Some(capture.clone());
        parser.access = None;
        parser.index_page = None;
        parser.webview = None;
        ctx.limits.max_requests = 0;
        let pages = parser.chapter_content(wasm, key, &mut ctx)?;
        // A guest returning a hard-coded chapter or using another endpoint
        // cannot turn an unrelated response into a successful manual capture.
        if capture.0.lock().map_err(|_| "source.conflict")?.is_some() {
            return Err("source.unsupported".into());
        }
        Ok(pages)
    }
}
