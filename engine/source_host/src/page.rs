//! Public, reader-selected book pages. Project an inert preview and strip site
//! controls before a user can choose any parser. No browser profile is used.
use crate::media::ManifestReview;
use crate::policy::{NetworkPolicy, validate_public_https_url};
use nextreader_source_sdk::page::{Action, Command, Operation, VERSION};
use nextreader_source_sdk::protocol::SourceResponse;
use scraper::{Html, Node};
use std::collections::HashSet;

pub const MAX_BYTES: usize = 1024 * 1024;
const INVALID: &str = "page.invalid";
const LIMIT: &str = "page.limit";
const DENIED: &str = "page.permission";

pub struct Document {
    url: String,
    markup: String,
}

impl Document {
    /// Only the sanitized markup is retained. The WebView receives an even
    /// narrower projection made from escaped text and fixed local tags.
    pub fn review(url: &str, input: &str) -> Result<(Self, Vec<u8>), String> {
        if input.len() > MAX_BYTES
            || input.bytes().filter(|b| *b == b'<').take(32_769).count() > 32_768
        {
            return Err(LIMIT.into());
        }
        let parsed = validate_public_https_url(url).map_err(|_| DENIED)?;
        if parsed.query().is_some() || parsed.as_str() != url || url.contains('\\') {
            return Err(DENIED.into());
        }
        let mut html = Html::parse_document(input);
        let mut strip = Vec::new();
        let mut elements = Vec::new();
        for entry in html.tree.root().descendants() {
            match entry.value() {
                Node::Element(el) => {
                    if el.name() == "input"
                        && el
                            .attr("type")
                            .is_some_and(|kind| kind.eq_ignore_ascii_case("password"))
                    {
                        return Err(DENIED.into());
                    }
                    if matches!(
                        el.name(),
                        "head"
                            | "style"
                            | "script"
                            | "noscript"
                            | "form"
                            | "button"
                            | "select"
                            | "textarea"
                            | "input"
                            | "iframe"
                            | "object"
                            | "template"
                            | "svg"
                            | "meta"
                            | "link"
                            | "base"
                            | "embed"
                            | "audio"
                            | "video"
                    ) || el.attr("hidden").is_some()
                        || el.attr("aria-hidden") == Some("true")
                    {
                        strip.push(entry.id());
                    } else {
                        elements.push(entry.id());
                    }
                }
                Node::Comment(_) => strip.push(entry.id()),
                Node::Text(s) => {
                    let label = s.trim().to_ascii_lowercase();
                    if [
                        "just a moment",
                        "verify you are human",
                        "checking your browser",
                        "sign in to continue",
                        "access denied",
                    ]
                    .iter()
                    .any(|phrase| label.starts_with(phrase))
                    {
                        return Err(DENIED.into());
                    }
                }
                _ => {}
            }
        }
        for id in strip {
            if let Some(mut item) = html.tree.get_mut(id) {
                item.detach();
            }
        }
        for id in elements {
            let Some(mut item) = html.tree.get_mut(id) else {
                continue;
            };
            if let Node::Element(el) = item.value() {
                el.attrs.retain(|(name, value)| match name.local.as_ref() {
                    "class" | "id" | "dir" | "title" | "alt" | "lang" => true,
                    "href" | "src" => {
                        !value.contains(['?', '#', '@', '\\'])
                            && !value.contains(char::is_control)
                            && (value.starts_with('/') || validate_public_https_url(value).is_ok())
                    }
                    _ => false,
                });
            }
        }
        let mut display = String::from(
            "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width,initial-scale=1\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; base-uri 'none'; form-action 'none'\"><body>",
        );
        let mut has_text = false;
        for text in html
            .root_element()
            .text()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            has_text = true;
            display.push_str("<p dir=auto>");
            for c in text.chars() {
                match c {
                    '&' => display.push_str("&amp;"),
                    '<' => display.push_str("&lt;"),
                    '>' => display.push_str("&gt;"),
                    _ => display.push(c),
                }
            }
            display.push_str("</p>");
            if display.len() > 2 * MAX_BYTES {
                return Err(LIMIT.into());
            }
        }
        if !has_text {
            return Err(INVALID.into());
        }
        let markup = html.html();
        if markup.len() > MAX_BYTES {
            return Err(LIMIT.into());
        }
        Ok((
            Self {
                url: url.into(),
                markup,
            },
            display.into_bytes(),
        ))
    }

    pub(crate) fn command(
        &self,
        key: &str,
        action: Action,
        review: &ManifestReview,
        policy: &NetworkPolicy,
    ) -> Result<Command, String> {
        if !review.page_actions.contains(&action) {
            return Err("page.unsupported".into());
        }
        if self.url != key || policy.validate_cached_response(key, "").is_err() {
            return Err(DENIED.into());
        }
        let origin = validate_public_https_url(key).map_err(|_| DENIED)?.origin();
        if !review
            .manifest
            .base_urls
            .iter()
            .any(|s| validate_public_https_url(s).is_ok_and(|base| base.origin() == origin))
        {
            return Err(DENIED.into());
        }
        Ok(Command {
            op: Operation::Page,
            version: VERSION,
            action,
            book_key: key.into(),
            url: self.url.clone(),
            html: self.markup.clone(),
        })
    }
}

pub(crate) fn checked_response(
    bytes: &[u8],
    command: &Command,
    policy: &NetworkPolicy,
) -> Result<SourceResponse, String> {
    let reply: SourceResponse = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    let title_ok = |title: &str| {
        !title.trim().is_empty() && title.len() <= 2048 && !title.contains(char::is_control)
    };
    match (&reply, command.action) {
        (SourceResponse::BookDetails { details }, Action::BookDetails)
            if details.key == command.book_key && title_ok(&details.title) => {}
        (SourceResponse::ChapterPage { page }, Action::Chapters)
            if !page.has_next_page && !page.chapters.is_empty() =>
        {
            let mut keys = HashSet::new();
            for row in &page.chapters {
                if !title_ok(&row.title)
                    || !keys.insert(&row.key)
                    || validate_public_https_url(&row.key).is_err()
                    || policy.validate_cached_response(&row.key, "").is_err()
                {
                    return Err(INVALID.into());
                }
            }
        }
        _ => return Err(INVALID.into()),
    }
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;
    const KEY: &str = "https://fixture.example.test/book/7";

    #[test]
    fn public_snapshot_and_parser_share_content_but_never_controls() {
        let input = r#"<html><head><title>not content</title><script>hidden</script></head>
        <body><div class="m-desc" data-test="private" onclick="hidden"><h1 class="tit">A &amp; B</h1></div>
        <p>أهلاً &lt;img onerror=hidden&gt;</p><a href="/chapter/1" title="chapter">first</a>
        <img src="/cover"><a href="/path?session=hidden">second</a>
        <style>hidden</style><!--private--><form><input value=private></form><div hidden>private</div></body></html>"#;
        let (page, display) = Document::review(KEY, input).expect("public");
        let text = String::from_utf8(display).expect("display");
        for value in [&text, &page.markup] {
            assert!(value.contains("أهلاً"));
            assert!(value.contains("A &amp; B"));
            assert!(!value.contains("private") && !value.contains("not content"));
            assert!(
                !value.contains("<script")
                    && !value.contains("session=")
                    && !value.contains("onclick")
            );
        }
        assert!(page.markup.contains("href=\"/chapter/1\""));
        assert!(!text.contains("href=") && !text.contains("src=") && !text.contains("<img"));
        assert!(text.contains("&lt;img"));
    }

    #[test]
    fn reject_empty_login_verification_and_oversize_content_before_supply() {
        for input in [
            "",
            "<script>only</script>",
            "<input type=PASSWORD>book",
            "<title>Just a moment...</title>book",
            "<div role='main'>Verify you are human</div>",
            "<iframe src='/login'>credentials</iframe>",
        ] {
            assert!(Document::review(KEY, input).is_err());
        }
        assert!(Document::review(KEY, &"x".repeat(MAX_BYTES + 1)).is_err());
        assert!(Document::review(KEY, &"<a>".repeat(32_769)).is_err());
        for url in [
            "http://localhost/book",
            "https://user@site.test/book",
            "https://site.test/a?token=x",
            "https://site.test/a#private",
        ] {
            assert!(Document::review(url, "<p>book</p>").is_err());
        }
    }

    #[test]
    fn chapter_list_must_be_complete_unique_and_approved() {
        let policy = NetworkPolicy::strict(vec!["https://fixture.example.test".to_owned()]);
        let command = Command {
            op: Operation::Page,
            version: VERSION,
            action: Action::Chapters,
            book_key: KEY.into(),
            url: KEY.into(),
            html: String::new(),
        };
        let check = |keys: &[&str], more| {
            let chapters: Vec<_> = keys
                .iter()
                .map(|key| serde_json::json!({"key":key,"title":"chapter"}))
                .collect();
            let reply = serde_json::json!({"kind":"chapter_page","page":{"chapters":chapters,"has_next_page":more}});
            checked_response(
                &serde_json::to_vec(&reply).expect("reply"),
                &command,
                &policy,
            )
        };
        let chapter = "https://fixture.example.test/chapter/1";
        assert!(check(&[chapter], false).is_ok());
        assert!(check(&[], false).is_err());
        assert!(check(&[chapter], true).is_err());
        assert!(check(&[chapter, chapter], false).is_err());
        assert!(check(&["https://unapproved.invalid/chapter/1"], false).is_err());
    }
}
