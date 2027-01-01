//! Host-side projection for novel sites that mix text nodes, breaks and art.
//! This is a pure parser. The reader still checks each requested asset.
use super::{INVALID, LIMIT, Url, Value, field};
use omnira_source_sdk::protocol::ChapterPageContent as Part;
use scraper::{ElementRef, Html, Node, Selector, node::Element};
use std::collections::HashSet;

const MAX_NODES: usize = 96 * 1024;
const MAX_BODY: usize = 2 * 1024 * 1024;

#[derive(Default)]
struct Chapter {
    parts: Vec<Part>,
    text: String,
    space: bool,
    bytes: usize,
    images: usize,
}

impl Chapter {
    fn append(&mut self, text: &str) {
        for c in text.chars() {
            if c.is_whitespace() {
                self.space = !self.text.is_empty();
            } else if !c.is_control() && c != '\u{200b}' && c != '\u{feff}' {
                if self.space {
                    self.text.push(' ');
                    self.space = false;
                }
                self.text.push(c);
            }
        }
    }

    fn push(&mut self, part: Part, bytes: usize) -> Result<(), String> {
        self.bytes += bytes;
        if self.parts.len() >= 8192 || self.bytes > MAX_BODY {
            return Err(LIMIT.into());
        }
        self.parts.push(part);
        Ok(())
    }

    fn end(&mut self) -> Result<(), String> {
        self.space = false;
        if !self.text.is_empty() {
            let text = std::mem::take(&mut self.text);
            let len = text.len();
            self.push(Part::Text { text }, len + 2)?;
        }
        Ok(())
    }

    fn image(&mut self, tag: &Element, base: &Url, _origins: &[&str]) -> Result<(), String> {
        let href = ["data-src", "data-original", "data-lazy-src", "src"]
            .iter()
            .filter_map(|attr| tag.attr(attr).map(str::trim))
            .filter(|s| !s.is_empty() && s.len() <= 4096)
            .filter_map(|s| base.join(s).ok())
            .find(public_reference);
        let Some(mut url) = href else { return Ok(()) };
        self.end()?;
        self.images += 1;
        if self.images > 128 {
            return Err(LIMIT.into());
        }
        url.set_fragment(None);
        let alt = tag
            .attr("alt")
            .map(str::trim)
            .filter(|s| !s.is_empty() && s.len() <= 4096 && !s.chars().any(char::is_control))
            .map(str::to_owned);
        let bytes = url.as_str().len() + alt.as_ref().map_or(0, String::len);
        self.push(
            Part::ImageUrl {
                url: url.into(),
                alt,
            },
            bytes,
        )
    }
}

fn public_reference(url: &Url) -> bool {
    url.scheme() == "https"
        && url.has_host()
        && url.as_str().len() <= 4096
        && url.username().is_empty()
        && url.password().is_none()
}

fn hidden(tag: &Element) -> bool {
    matches!(
        tag.name(),
        "head"
            | "noscript"
            | "script"
            | "style"
            | "template"
            | "iframe"
            | "svg"
            | "canvas"
            | "form"
            | "button"
            | "object"
            | "nav"
            | "audio"
            | "video"
            | "textarea"
            | "select"
    ) || tag.attr("hidden").is_some()
        || tag
            .attr("aria-hidden")
            .is_some_and(|s| s.eq_ignore_ascii_case("true"))
        || tag.attr("style").is_some_and(|style| {
            style
                .split(';')
                .filter_map(|s| s.split_once(':'))
                .any(|(key, value)| {
                    let key = key.trim();
                    let value = value.split('!').next().unwrap_or_default().trim();
                    (key.eq_ignore_ascii_case("display") && value.eq_ignore_ascii_case("none"))
                        || (key.eq_ignore_ascii_case("visibility")
                            && value.eq_ignore_ascii_case("hidden"))
                })
        })
}

fn boundary(name: &str) -> bool {
    matches!(
        name,
        "div"
            | "p"
            | "br"
            | "hr"
            | "blockquote"
            | "article"
            | "figure"
            | "figcaption"
            | "li"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "header"
            | "footer"
            | "section"
            | "pre"
            | "dt"
            | "dd"
            | "tr"
            | "td"
            | "th"
    )
}

pub(super) fn project(input: &Value) -> Result<Value, String> {
    let html = field(input, "html", MAX_BODY)?;
    let base = Url::parse(field(input, "base_url", 4096)?).map_err(|_| INVALID)?;
    let origins = input["image_origins"].as_array().ok_or(INVALID)?;
    if !public_reference(&base) || origins.len() > 32 || html.trim().is_empty() {
        return Err(INVALID.into());
    }
    let origins = origins
        .iter()
        .map(|value| {
            let raw = value.as_str().filter(|s| s.len() <= 512).ok_or(INVALID)?;
            let url = Url::parse(raw).map_err(|_| INVALID)?;
            if !public_reference(&url) || url.origin().ascii_serialization() != raw {
                return Err(INVALID);
            }
            Ok(raw)
        })
        .collect::<Result<Vec<_>, _>>()?;
    let skip = field(input, "skip_selector", 1024)?.trim();
    let doc = Html::parse_fragment(html);
    if doc.tree.nodes().take(MAX_NODES + 1).count() > MAX_NODES {
        return Err(LIMIT.into());
    }
    let mut skipped = HashSet::new();
    if !skip.is_empty() {
        let selector = Selector::parse(skip).map_err(|_| INVALID)?;
        skipped.extend(doc.select(&selector).map(|el| el.id()));
    }

    // Iterative enter/leave traversal preserves text after an inline element
    // and avoids recursion on deep or malformed documents.
    let mut chapter = Chapter::default();
    let mut stack = vec![(doc.tree.root(), 0, false)];
    while let Some((node, depth, closing)) = stack.pop() {
        if depth > 128 {
            return Err(LIMIT.into());
        }
        if closing {
            chapter.end()?;
            continue;
        }
        if let Node::Text(text) = node.value() {
            chapter.append(text);
            continue;
        }
        if let Some(el) = ElementRef::wrap(node) {
            let tag = el.value();
            if hidden(tag) || skipped.contains(&el.id()) {
                continue;
            }
            if tag.name() == "img" {
                chapter.image(tag, &base, &origins)?;
                continue;
            }
            if boundary(tag.name()) {
                chapter.end()?;
                stack.push((node, depth, true));
            }
        }
        stack.extend(node.children().rev().map(|child| (child, depth + 1, false)));
    }
    chapter.end()?;
    // A valid fragment may contain only separators or excluded material.
    // Let the guest try its remaining content. The reader still requires a
    // complete final chapter with visible text or approved images.
    serde_json::to_value(chapter.parts).map_err(|_| INVALID.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn fragment(html: &str) -> Value {
        json!({
            "html": html,
            "base_url": "https://reader.example.test/works/14",
            "image_origins": ["https://reader.example.test"],
            "skip_selector": ".notes"
        })
    }

    #[test]
    fn a_filtered_fragment_can_be_empty_without_exposing_hidden_parts() {
        for html in [
            "<p><br></p>",
            "<p>&nbsp;</p>",
            "<div class='notes'><p>Afterword</p></div>",
            "<p hidden>Preview</p>",
        ] {
            assert_eq!(project(&fragment(html)), Ok(json!([])));
        }
        // Public HTTPS images from external CDNs are preserved.
        assert_eq!(
            project(&fragment(
                "<p hidden>Preview</p><img src='https://elsewhere.example.test/drawing'>"
            )),
            Ok(
                json!([{"kind": "image_url", "url": "https://elsewhere.example.test/drawing", "alt": null}])
            )
        );
    }

    #[test]
    fn projection_preserves_errors_even_when_no_text_would_survive() {
        assert_eq!(project(&fragment(" ")), Err(INVALID.into()));
        let mut invalid = fragment("<br>");
        invalid["skip_selector"] = json!("[");
        assert_eq!(project(&invalid), Err(INVALID.into()));
        let mut invalid = fragment("<br>");
        invalid["image_origins"] = json!(["https://reader.example.test/private"]);
        assert_eq!(project(&invalid), Err(INVALID.into()));
        let deep = "<div>".repeat(130);
        assert_eq!(project(&fragment(&deep)), Err(LIMIT.into()));
    }
}
