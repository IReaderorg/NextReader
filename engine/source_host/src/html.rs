use scraper::{Element, Html, Selector};
use std::collections::HashMap;

const MAX_HTML_BYTES: usize = 4 * 1024 * 1024;
const MAX_HANDLES: usize = 8192;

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

/// Bounded per-call HTML handle table backed by `scraper`.
/// Allows `.wasm` sources to query HTML with CSS selectors without bundling an HTML parser.
#[derive(Default)]
pub struct HtmlTable {
    next_id: i32,
    entries: HashMap<i32, Entry>,
}

impl HtmlTable {
    pub fn new() -> Self {
        Self {
            next_id: 1,
            entries: HashMap::new(),
        }
    }

    fn insert(&mut self, entry: Entry) -> Result<i32, String> {
        if self.entries.len() >= MAX_HANDLES {
            return Err("HTML handle limit reached".into());
        }
        let id = self.next_id;
        self.next_id = self
            .next_id
            .checked_add(1)
            .ok_or_else(|| "HTML handle overflow".to_string())?;
        self.entries.insert(id, entry);
        Ok(id)
    }

    pub fn parse(&mut self, html: &str) -> Result<i32, String> {
        if html.len() > MAX_HTML_BYTES {
            return Err("HTML document exceeds 4 MiB limit".into());
        }
        let parsed = Html::parse_document(html);
        self.insert(Entry::Document(parsed))
    }

    pub fn select(&mut self, handle: i32, selector_str: &str) -> Result<Vec<i32>, String> {
        if selector_str.is_empty() || selector_str.len() > 1024 {
            return Err("invalid CSS selector length".into());
        }
        let selector = Selector::parse(selector_str)
            .map_err(|_| format!("invalid CSS selector: {selector_str}"))?;
        let fragments: Vec<Html> = {
            let entry = self
                .entries
                .get(&handle)
                .ok_or_else(|| "unknown HTML handle".to_string())?;
            entry
                .html()
                .select(&selector)
                .map(|el| Html::parse_fragment(&el.html()))
                .collect()
        };
        let mut out = Vec::with_capacity(fragments.len());
        for frag in fragments {
            out.push(self.insert(Entry::Fragment(frag))?);
        }
        Ok(out)
    }

    pub fn text(&self, handle: i32) -> Result<String, String> {
        let entry = self
            .entries
            .get(&handle)
            .ok_or_else(|| "unknown HTML handle".to_string())?;
        let text: String = entry.html().root_element().text().collect();
        Ok(text)
    }

    pub fn attr(&self, handle: i32, name: &str) -> Result<Option<String>, String> {
        let entry = self
            .entries
            .get(&handle)
            .ok_or_else(|| "unknown HTML handle".to_string())?;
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
        let entry = self
            .entries
            .get(&handle)
            .ok_or_else(|| "unknown HTML handle".to_string())?;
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
        self.entries.remove(&handle);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
