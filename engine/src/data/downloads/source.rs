//! Installed-source authorization and response conversion.
use super::worker::Task;
use crate::data::wasm_sources::{self, WasmChapterPageContent};
use crate::domain::downloads::DownloadFailure as Failure;
use nextreader_source_host::webview::WEBVIEW_REQUIRED_MARKER;

pub(super) struct Issue {
    pub failure: Failure,
    pub request: Option<String>,
}

impl From<Failure> for Issue {
    fn from(failure: Failure) -> Self {
        Self {
            failure,
            request: None,
        }
    }
}

type Identity = (String, u32, Vec<String>);

fn authorize(dir: &str, task: &Task) -> Result<Identity, Failure> {
    let source = wasm_sources::list_sources(dir)
        .map_err(|_| Failure::Storage)?
        .into_iter()
        .find(|s| s.enabled && s.id == task.source_id && (!task.terminal || !s.nsfw))
        .ok_or(Failure::Unavailable)?;
    #[cfg(any(test, target_os = "android"))]
    if task.owner.starts_with("android-v1:") && !super::worker::scheduled::approved(task, &source) {
        return Err(Failure::Changed);
    }
    wasm_sources::check_linked_origin(&task.url, &source.approved_origins)
        .map_err(|_| Failure::Changed)?;
    Ok((source.sha256, source.version, source.approved_origins))
}

pub(super) fn fetch(
    host: &nextreader_source_host::runtime::WasmSourceHost,
    dir: &str,
    task: &Task,
    current: &dyn Fn() -> bool,
) -> Result<String, Issue> {
    let identity = {
        let _guard = wasm_sources::source_guard();
        authorize(dir, task)?
    };
    let result = wasm_sources::source_chapter_content_checked(
        host,
        dir,
        &task.source_id,
        &task.url,
        Some(task.cancelled.clone()),
        || current() && authorize(dir, task).is_ok_and(|actual| actual == identity),
    );
    let pages = result.map_err(|e| classify(&e, &task.url))?;
    Ok(text(pages)?)
}

fn classify(message: &str, url: &str) -> Issue {
    match message {
        "downloads.stale" | "catalog.stale" => return Failure::Changed.into(),
        "catalog.storage" => return Failure::Storage.into(),
        "catalog.limit" => return Failure::Content.into(),
        _ => {}
    }
    if !message.contains(WEBVIEW_REQUIRED_MARKER) {
        return Failure::Network.into();
    }
    let Some(request) = wasm_sources::verified_marker(message, [url]) else {
        return Failure::Content.into();
    };
    Issue {
        failure: Failure::Verification,
        request: Some(request),
    }
}

pub(super) fn text(pages: Vec<WasmChapterPageContent>) -> Result<String, Failure> {
    let mut body = String::new();
    for page in pages {
        let Some(part) = page
            .text
            .as_deref()
            .into_iter()
            .chain(page.html.as_deref())
            .map(str::trim)
            .find(|s| !s.is_empty())
        else {
            continue;
        };
        if !body.is_empty() {
            body.push_str("\n\n");
        }
        if body.len() + part.len() > 8 * 1024 * 1024 {
            return Err(Failure::Content);
        }
        body.push_str(part);
    }
    Ok(body)
}

#[cfg(test)]
mod tests {
    use super::*;
    use nextreader_source_host::webview::parse_webview_required;

    #[test]
    fn only_bounded_same_origin_verification_data_reaches_the_renderer() {
        let chapter = "https://story.example/chapter";
        let allowed = classify(
            &format!(
                r#"sensitive: {WEBVIEW_REQUIRED_MARKER}{{"url":"https://story.example/verify","wait_selector":"article","timeout_ms":4294967295,"private":"discard"}} diagnostic"#
            ),
            chapter,
        );
        assert_eq!(allowed.failure, Failure::Verification);
        let marker = allowed.request.expect("request");
        assert!(marker.starts_with(WEBVIEW_REQUIRED_MARKER));
        assert!(!marker.contains("sensitive"));
        assert!(!marker.contains("discard"));
        let request = parse_webview_required(&marker).expect("safe marker");
        assert_eq!(request.timeout_ms, Some(90_000));
        assert_eq!(request.wait_selector.as_deref(), Some("article"));
        for url in [
            "https://other.example/verify",
            "https://story.example.attacker.example/",
            "https://secret@story.example/",
            "http://127.0.0.1/",
            "file:///private",
            "https://story.example:8443/",
            "https://story.example/path#fragment",
        ] {
            let result = classify(
                &format!(r#"{WEBVIEW_REQUIRED_MARKER}{{"url":"{url}"}}"#),
                chapter,
            );
            assert_eq!(result.failure, Failure::Content);
            assert!(result.request.is_none());
        }
        let oversized = classify(
            &format!(
                r#"{WEBVIEW_REQUIRED_MARKER}{{"url":"{chapter}","wait_selector":"{}"}}"#,
                "a".repeat(513)
            ),
            chapter,
        );
        assert!(oversized.request.is_none());
        assert_eq!(classify("catalog.stale", chapter).failure, Failure::Changed);
        assert_eq!(
            classify("catalog.storage", chapter).failure,
            Failure::Storage
        );
        assert_eq!(classify("catalog.limit", chapter).failure, Failure::Content);
        let normal = classify("private source failure", chapter);
        assert_eq!(normal.failure, Failure::Network);
        assert!(normal.request.is_none());
    }
}
