use crate::runtime::MAX_GUEST_PAYLOAD;
use scraper::{Element, ElementRef, Html, Node, Selector};
use std::collections::HashMap;

#[cfg(test)]
const MAX_HTML_BYTES: usize = 16 * 1024 * 1024;
#[cfg(not(test))]
const MAX_HTML_BYTES: usize = 64 * 1024 * 1024;
#[cfg(test)]
const MAX_HANDLES: usize = 8192;
#[cfg(not(test))]
const MAX_HANDLES: usize = 500_000;
const BYTE_LIMIT: &str = "HTML byte limit reached";

enum Entry {
    Document(Html),
    Fragment(Html),
}

impl Entry {
    fn html(&self) -> &Html {
        match self {
            Entry::Document(h) | Entry::Fragment(h) => h,
        }
    }
}

// scraper serializes a whole element at once. Check its unescaped content
// before allocating that temporary string, then charge the actual markup,
// including escapes and closing tags, before parsing any fragments.
fn fragment_markup(element: ElementRef<'_>, remaining: &mut usize) -> Result<String, String> {
    let mut room = *remaining;
    for node in element.descendants() {
        let bytes = match node.value() {
            Node::Element(tag) => tag
                .attrs()
                .fold(tag.name().len() + 2, |size, (key, value)| {
                    size + key.len() + value.len() + 4
                }),
            Node::Text(text) => text.len(),
            Node::Comment(text) => text.len(),
            _ => 0,
        };
        room = room.checked_sub(bytes).ok_or(BYTE_LIMIT)?;
    }
    let markup = element.html();
    *remaining = remaining.checked_sub(markup.len()).ok_or(BYTE_LIMIT)?;
    Ok(markup)
}

/// Bounded per-call HTML handle table backed by `scraper`.
/// Allows `.wasm` sources to query HTML with CSS selectors without bundling an HTML parser.
pub struct HtmlTable {
    next_id: i32,
    // Charge input bytes for documents and serialized bytes for fragments.
    // One guest payload covers all handles still owned by this invocation.
    live_bytes: usize,
    entries: HashMap<i32, (Entry, usize)>,
}

impl Default for HtmlTable {
    fn default() -> Self {
        Self::new()
    }
}

impl HtmlTable {
    pub fn new() -> Self {
        Self {
            next_id: 1,
            live_bytes: 0,
            entries: HashMap::new(),
        }
    }

    fn entry(&self, handle: i32) -> Result<&Entry, String> {
        self.entries
            .get(&handle)
            .map(|(entry, _)| entry)
            .ok_or_else(|| "unknown HTML handle".to_string())
    }

    fn check_handles(&self, count: usize) -> Result<(), String> {
        if count > MAX_HANDLES - self.entries.len() {
            return Err("HTML handle limit reached".into());
        }
        if self.next_id.checked_add(count as i32).is_none() {
            return Err("HTML handle overflow".into());
        }
        Ok(())
    }

    // The full batch has passed both budgets and the handle range check.
    fn insert(&mut self, entry: Entry, bytes: usize) -> i32 {
        let id = self.next_id;
        self.next_id += 1;
        self.live_bytes += bytes;
        self.entries.insert(id, (entry, bytes));
        id
    }

    pub fn parse(&mut self, html: &str) -> Result<i32, String> {
        if html.len() > MAX_HTML_BYTES {
            return Err("HTML document exceeds limit".into());
        }
        self.check_handles(1)?;
        if html.len() > MAX_GUEST_PAYLOAD - self.live_bytes {
            return Err(BYTE_LIMIT.into());
        }
        Ok(self.insert(Entry::Document(Html::parse_document(html)), html.len()))
    }

    pub fn select(&mut self, handle: i32, selector_str: &str) -> Result<Vec<i32>, String> {
        if selector_str.is_empty() || selector_str.len() > 1024 {
            return Err("invalid CSS selector length".into());
        }
        let selector = Selector::parse(selector_str)
            .map_err(|_| format!("invalid CSS selector: {selector_str}"))?;
        // Look one past capacity using borrowed nodes only. Never collect
        // a document's worth of parsed fragments to discover it cannot fit.
        let matches: Vec<_> = self
            .entry(handle)?
            .html()
            .select(&selector)
            .take(MAX_HANDLES - self.entries.len() + 1)
            .collect();
        self.check_handles(matches.len())?;

        // Stage bounded markup. A failed selection changes neither the table
        // nor the ID cursor, so a smaller selection can be retried immediately.
        let mut remaining = MAX_GUEST_PAYLOAD - self.live_bytes;
        let mut fragments = Vec::with_capacity(matches.len());
        for element in matches {
            fragments.push(fragment_markup(element, &mut remaining)?);
        }
        Ok(fragments
            .into_iter()
            .map(|markup| self.insert(Entry::Fragment(Html::parse_fragment(&markup)), markup.len()))
            .collect())
    }

    pub fn text(&self, handle: i32) -> Result<String, String> {
        let entry = self.entry(handle)?;
        let text: String = entry.html().root_element().text().collect();
        Ok(text)
    }

    pub fn attr(&self, handle: i32, name: &str) -> Result<Option<String>, String> {
        let entry = self.entry(handle)?;
        let target = match entry {
            Entry::Fragment(h) => h
                .root_element()
                .first_element_child()
                .unwrap_or_else(|| h.root_element()),
            Entry::Document(h) => h.root_element(),
        };
        Ok(target.value().attr(name).map(ToString::to_string))
    }

    pub fn outer_html(&self, handle: i32) -> Result<String, String> {
        let entry = self.entry(handle)?;
        let html = match entry {
            Entry::Fragment(h) => h
                .root_element()
                .first_element_child()
                .map(|el| el.html())
                .unwrap_or_else(|| h.root_element().html()),
            Entry::Document(h) => h.root_element().html(),
        };
        Ok(html)
    }

    pub fn drop_handle(&mut self, handle: i32) {
        if let Some((_, bytes)) = self.entries.remove(&handle) {
            self.live_bytes -= bytes;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn default_table_never_returns_the_guest_failure_handle() {
        let mut table = HtmlTable::default();
        assert!(table.parse("<p>first</p>").expect("first") > 0);
    }

    #[test]
    fn a_failed_batch_does_not_consume_the_last_handle() {
        let mut table = HtmlTable::new();
        let html = format!("<p>A</p><p>B</p>{}", "<br>".repeat(MAX_HANDLES - 2));
        let doc = table.parse(&html).expect("document");
        let held = table.select(doc, "br").expect("fill table");
        assert_eq!(held.len(), MAX_HANDLES - 2);
        assert!(table.select(doc, "p").is_err());
        let first = table.select(doc, "p:first-of-type").expect("smaller retry");
        assert_eq!(first.len(), 1);
        assert_eq!(table.text(first[0]).expect("first"), "A");
        assert!(table.select(doc, "missing").expect("empty").is_empty());
        assert!(table.parse("<p>C</p>").is_err());
        table.drop_handle(held[0]);
        assert!(table.parse("<p>C</p>").is_ok());
    }

    #[test]
    fn failed_handle_range_does_not_partly_advance_the_cursor() {
        let mut table = HtmlTable::new();
        let doc = table.parse("<p>A</p><p>B</p>").expect("document");
        table.next_id = i32::MAX - 1;
        assert!(table.select(doc, "p").is_err());
        assert_eq!(
            table.select(doc, "p:first-of-type").expect("last handle"),
            [i32::MAX - 1]
        );
        assert!(table.parse("no ids left").is_err());
    }

    #[test]
    fn documents_and_fragments_share_a_budget_and_drop_refunds_once() {
        let mut table = HtmlTable::new();
        let pair = "<p>A</p><p>B</p><a title='more'>B</a><b>&amp;</b>";
        let spare = "<p>A</p>".len();
        let source = format!("{pair}{}", " ".repeat(MAX_HTML_BYTES - pair.len() - spare));
        let doc = table.parse(&source).expect("document");
        let filler = table.parse(&"x".repeat(MAX_HTML_BYTES)).expect("second");
        assert!(table.select(doc, "a").is_err());
        // Escaping can make a short text node exceed the remaining bytes.
        assert!(table.select(doc, "b").is_err());
        assert!(table.select(doc, "p").is_err());
        let first = table.select(doc, "p:first-of-type").expect("fits exactly");
        assert_eq!(first.len(), 1);
        assert!(table.parse("x").is_err());
        table.drop_handle(first[0]);
        table.drop_handle(first[0]);
        assert!(table.parse(&"x".repeat(spare + 1)).is_err());
        assert!(table.parse(&"x".repeat(spare)).is_ok());
        table.drop_handle(filler);
        let rows = table.select(doc, "p").expect("retry both");
        table.drop_handle(doc);
        assert_eq!(rows.len(), 2);
        assert_eq!(table.text(rows[1]).expect("independent fragment"), "B");
    }

    #[test]
    fn dropping_the_parent_preserves_nested_text_order_and_attributes() {
        let mut table = HtmlTable::new();
        let doc = table
            .parse("<article><a href='/a'>One</a><a href='/b'>Two</a></article>")
            .expect("document");
        let article = table.select(doc, "article").expect("article")[0];
        table.drop_handle(doc);
        let links = table.select(article, "a").expect("links");
        table.drop_handle(article);
        assert_eq!(links.len(), 2);
        assert_eq!(
            table.attr(links[0], "href").expect("key").as_deref(),
            Some("/a")
        );
        assert_eq!(table.text(links[1]).expect("text"), "Two");
        assert_eq!(
            table.outer_html(links[1]).expect("html"),
            r#"<a href="/b">Two</a>"#
        );
    }

    #[test]
    fn parses_selects_reads_text_and_attributes() {
        let mut table = HtmlTable::new();
        let doc = table
            .parse(r#"<html><body><article class="book"><a href="/b/1">Starlight</a></article></body></html>"#)
            .expect("parse");
        let items = table.select(doc, "article.book a").expect("select");
        assert_eq!(items.len(), 1);
        assert_eq!(table.text(items[0]).expect("text"), "Starlight");
        assert_eq!(
            table.attr(items[0], "href").expect("attr").as_deref(),
            Some("/b/1")
        );
    }
}
