//! Public, reader-selected book pages. Project an inert preview and strip site
//! controls before a user can choose any parser. No browser profile is used.
use crate::media::ManifestReview;
use crate::policy::{NetworkPolicy, validate_public_https_url};
use omnira_source_sdk::page::{Action, Command, Operation, VERSION};
use omnira_source_sdk::protocol::SourceResponse;
use scraper::{Html, Node};
use std::collections::HashSet;

pub const MAX_BYTES: usize = 1024 * 1024;
pub const REVIEW_LIFETIME: std::time::Duration = std::time::Duration::from_secs(180);
const INVALID: &str = "page.invalid";
const LIMIT: &str = "page.limit";
const DENIED: &str = "page.permission";

fn restricted_label(text: impl Iterator<Item = char>) -> bool {
    let prefix: String = text
        .filter(|c| !c.is_whitespace())
        .take(32)
        .map(|c| c.to_ascii_lowercase())
        .collect();
    [
        "justamoment",
        "verifyyouarehuman",
        "checkingyourbrowser",
        "signintocontinue",
        "accessdenied",
    ]
    .iter()
    .any(|phrase| prefix.starts_with(phrase))
}

pub struct Document {
    url: String,
    markup: String,
}

impl Document {
    /// Only the sanitized markup is retained. The WebView receives an even
    /// narrower projection made from escaped text and fixed local tags.
    pub fn review(url: &str, input: &str) -> Result<(Self, Vec<u8>), String> {
        let (document, lines) = Self::review_plain(url, input)?;
        Ok((document, display(&lines)?))
    }

    /// A browser gets inert text instead of a second interactive document.
    /// Keep chunks small enough to lay out lazily, even for one long line.
    pub fn review_plain(url: &str, input: &str) -> Result<(Self, Vec<String>), String> {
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
                        && (el
                            .attr("type")
                            .is_some_and(|kind| kind.eq_ignore_ascii_case("password"))
                            || el.attr("autocomplete").is_some_and(|tokens| {
                                tokens.split_ascii_whitespace().any(|token| {
                                    matches!(
                                        token.to_ascii_lowercase().as_str(),
                                        "username"
                                            | "current-password"
                                            | "new-password"
                                            | "one-time-code"
                                    )
                                })
                            }))
                        || (el.name() == "iframe"
                            && el
                                .attr("src")
                                .is_some_and(|url| url.contains("challenges.cloudflare.com")))
                        || el.attr("id").is_some_and(|id| {
                            matches!(
                                id,
                                "challenge-form"
                                    | "challenge-running"
                                    | "challenge-stage"
                                    | "challenge-error-text"
                                    | "cf-please-wait"
                            )
                        })
                        || el.attr("class").is_some_and(|s| {
                            s.split_ascii_whitespace().any(|v| v == "cf-turnstile")
                        })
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
                Node::Text(s) if restricted_label(s.chars()) => return Err(DENIED.into()),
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
                // The marker labels text already shown to the reader. Never
                // forward arbitrary microdata values, identifiers or URLs.
                let author_span = el.name() == "span" && el.attr("itemprop") == Some("author");
                el.attrs.retain(|(name, value)| match name.local.as_ref() {
                    "class" | "id" | "dir" | "title" | "alt" | "lang" => true,
                    "itemprop" => author_span,
                    "href" | "src" => {
                        !value.is_empty()
                            && !value.contains(['?', '#', '@', '\\'])
                            && !value.contains(|c: char| c.is_control() || c.is_whitespace())
                            && !value.starts_with("//")
                            && parsed.join(value).is_ok_and(|link| {
                                link.scheme() == "https" && link.origin() == parsed.origin()
                            })
                    }
                    _ => false,
                });
            }
        }
        let mut lines = Vec::new();
        let mut bytes = 0;
        for mut text in html
            .root_element()
            .text()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            bytes += text.len();
            if bytes > MAX_BYTES {
                return Err(LIMIT.into());
            }
            while !text.is_empty() {
                if lines.len() == 8192 {
                    return Err(LIMIT.into());
                }
                let end = text.floor_char_boundary(4096);
                lines.push(text[..end].to_owned());
                text = &text[end..];
            }
        }
        if lines.is_empty() {
            return Err(INVALID.into());
        }
        // Inline tags may split one prompt across several text nodes.
        if restricted_label(lines.iter().flat_map(|line| line.chars())) {
            return Err(DENIED.into());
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
            lines,
        ))
    }

    /// A captured chapter is a single in-memory response for the guest.
    /// Only a Document which has passed the public-page scrubber can be used.
    pub(crate) fn into_chapter(self) -> omnira_source_sdk::protocol::HostHttpResponse {
        omnira_source_sdk::protocol::HostHttpResponse {
            status: 200,
            final_url: self.url,
            body: self.markup,
            headers: [("content-type".into(), "text/html; charset=utf-8".into())].into(),
        }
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

fn display(lines: &[String]) -> Result<Vec<u8>, String> {
    let mut display = String::from(
        "<!doctype html><meta charset=utf-8><meta name=viewport content=\"width=device-width,initial-scale=1\"><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; base-uri 'none'; form-action 'none'\"><body>",
    );
    for text in lines {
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
    Ok(display.into_bytes())
}

pub(crate) fn checked_response(
    bytes: &[u8],
    command: &Command,
    policy: &NetworkPolicy,
) -> Result<SourceResponse, String> {
    let reply: SourceResponse = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    let title_ok = |title: &str| {
        !title.trim().is_empty()
            && title.len() <= 2048
            && !title.contains(char::is_control)
            && !restricted_label(title.chars())
    };
    match (&reply, command.action) {
        (SourceResponse::Error { message }, _) => {
            return Err(crate::runtime::guest_code(message).into());
        }
        (SourceResponse::BookDetails { details }, Action::BookDetails)
            if details.key == command.book_key && title_ok(&details.title) => {}
        (SourceResponse::ChapterPage { page }, Action::Chapters)
            if !page.has_next_page && !page.chapters.is_empty() =>
        {
            let mut keys = HashSet::new();
            for row in &page.chapters {
                let key = validate_public_https_url(&row.key).map_err(|_| INVALID)?;
                if !title_ok(&row.title)
                    || key.query().is_some()
                    || !keys.insert(key)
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
    fn plain_text_is_lossless_bounded_and_excludes_controls() {
        let run = format!("{}字{}", "a".repeat(4095), "🦋".repeat(2010));
        let input = format!("<script>secret</script><p>A &amp; B</p><p>{run}</p>");
        let (page, lines) = Document::review_plain(KEY, &input).expect("plain");
        assert_eq!(lines[0], "A & B");
        assert_eq!(lines[1..].concat(), run);
        assert!(lines.iter().all(|l| !l.is_empty() && l.len() <= 4096));
        assert!(!page.markup.contains("secret"));
        assert_eq!(
            page.markup,
            Document::review(KEY, &input).expect("native").0.markup
        );
        assert!(Document::review_plain(KEY, &"<p>x</p>".repeat(8193)).is_err());
        assert!(Document::review_plain(KEY, "<p hidden>secret</p>").is_err());
    }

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
    fn only_visible_author_spans_keep_the_parser_marker() {
        let input = r#"<h1>Lantern</h1>
        <span itemprop="author" itemscope itemtype="private-type" itemid="private-id"
              itemref="private-ref" content="private-content" data-name="private-data"
              custom="private-attribute" onclick="private-handler">Mira &amp; Co</span>
        <span itemprop="author editor">Editor</span><span itemprop="private-marker">Guest</span>
        <strong itemprop="author">Publisher</strong>
        <span hidden itemprop="author">private-hidden</span>
        <div aria-hidden="true"><span itemprop="author">private-nested</span></div>
        <input type="hidden" itemprop="author" value="private-field">
        <meta itemprop="author" content="private-meta">
        <figure class="cover"><img src="/covers/lantern.jpg" data-src="/private-lazy"></figure>
        <img itemprop="author" data-src="/private-only"><img src="/private-art?x=1">
        <img src="https://other.invalid/private-cover">"#;
        let (page, lines) = Document::review_plain(KEY, input).expect("public page");
        assert_eq!(
            lines,
            ["Lantern", "Mira & Co", "Editor", "Guest", "Publisher"]
        );

        let html = Html::parse_document(&page.markup);
        let selector = scraper::Selector::parse("span[itemprop=author]").expect("author selector");
        let author = html.select(&selector).next().expect("reviewed author");
        assert_eq!(author.text().collect::<String>(), "Mira & Co");
        assert_eq!(author.value().attrs.len(), 1);
        assert_eq!(page.markup.matches("itemprop=").count(), 1);
        assert!(!page.markup.contains("private"));
        assert!(!page.markup.contains("data-"));
        assert!(!page.markup.contains("<input"));
        assert_eq!(page.markup.matches("src=").count(), 1);
        assert!(page.markup.contains(r#"src="/covers/lantern.jpg""#));

        let (native, bytes) = Document::review(KEY, input).expect("native review");
        assert_eq!(native.markup, page.markup);
        let preview = String::from_utf8(bytes).expect("preview");
        assert!(preview.contains("<p dir=auto>Mira &amp; Co</p>"));
        assert!(preview.contains("default-src 'none'"));
        for excluded in ["private", "itemprop", "<span", "<img", "src=", "/covers/"] {
            assert!(!preview.contains(excluded));
        }
    }

    #[test]
    fn reject_empty_login_verification_and_oversize_content_before_supply() {
        for input in [
            "",
            "<script>only</script>",
            "<input type=PASSWORD>book",
            "<input autocomplete='section-login USERNAME'>book",
            "<input autocomplete='one-time-code'>book",
            "<iframe src='https://challenges.cloudflare.com/'>validation</iframe>book",
            "<span class='notice cf-turnstile'>book</span>",
            "<div id='challenge-running'>book</div>",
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
    fn an_inline_sign_in_prompt_is_never_book_metadata() {
        let sign_in = "<h1 class='title'>Sign in <strong>to continue</strong></h1>";
        assert!(Document::review_plain(KEY, sign_in).is_err());
        assert!(Document::review(KEY, sign_in).is_err());
        let title = "<h1 class='title'>Part <strong>two</strong></h1>";
        assert!(Document::review_plain(KEY, title).is_ok());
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
        for (message, code) in [
            ("page.incomplete", "page.incomplete"),
            (
                "page.incomplete private response",
                "source.invalid_response",
            ),
        ] {
            let reply = SourceResponse::Error {
                message: message.into(),
            };
            let bytes = serde_json::to_vec(&reply).expect("guest reply");
            assert_eq!(
                checked_response(&bytes, &command, &policy).err().as_deref(),
                Some(code)
            );
        }
        assert!(check(&[chapter], false).is_ok());
        assert!(check(&[], false).is_err());
        assert!(check(&[chapter], true).is_err());
        assert!(check(&[chapter, chapter], false).is_err());
        // Distinct strings still name one destination after URL parsing.
        for alias in [
            "https://fixture.example.test:443/chapter/1",
            "https://FIXTURE.example.test/chapter/1",
            "https://fixture.example.test/book/../chapter/1",
        ] {
            assert!(check(&[chapter, alias], false).is_err());
        }
        assert!(check(&[chapter, "https://fixture.example.test/chapter/2"], false).is_ok());
        assert!(check(&["https://unapproved.invalid/chapter/1"], false).is_err());
    }
}
