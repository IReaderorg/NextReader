use nextreader_source_sdk::Source;
use nextreader_source_sdk::host::{html::Node, http, settings, webview};
use nextreader_source_sdk::protocol::{
    BookDetails, BookPage, ChapterPage, ChapterPageContent, FilterDef, FilterValue,
    HostHttpRequest, Listing, SourceManifest,
};
use nextreader_source_sdk::simple::{
    SimpleHtmlSite, encode_query_component, extract_chapters, extract_details, resolve_relative,
};

#[cfg(feature = "extensions")]
mod extensions;

#[derive(Default)]
pub struct FixtureNovel;

impl FixtureNovel {
    fn base_url(&self) -> String {
        settings::get("base_url").unwrap_or_else(|| "https://fixture.example.test".into())
    }
}

impl Source for FixtureNovel {
    fn manifest(&self) -> SourceManifest {
        SourceManifest {
            id: "test.fixture.novel".into(),
            name: "Fixture Novel".into(),
            lang: "en".into(),
            version: 1,
            nsfw: false,
            base_urls: vec![self.base_url()],
            supports_latest: true,
            description: "Synthetic test-only Rust WASM novel source.".into(),
        }
    }

    fn listings(&self) -> Vec<Listing> {
        vec![Listing::popular(), Listing::latest()]
    }

    fn filters(&self) -> Vec<FilterDef> {
        vec![FilterDef::Select {
            id: "genre".into(),
            label: "Genre".into(),
            options: vec!["All".into(), "Fantasy".into(), "Sci-Fi".into()],
        }]
    }

    fn get_book_list(
        &self,
        listing_id: &str,
        page: u32,
        _filters: &[FilterValue],
    ) -> Result<BookPage, String> {
        let base = self.base_url();
        let site = SimpleHtmlSite {
            base_url: &base,
            item_selector: "article.book",
            title_selector: "h2",
            link_selector: "a.link",
            author_selector: Some(".author"),
            cover_selector: Some("img.cover"),
            next_page_selector: Some("a.next"),
        };
        let url = format!("{base}/{listing_id}?page={page}");
        site.fetch_book_page(&url)
    }

    fn search(&self, query: &str, page: u32, _filters: &[FilterValue]) -> Result<BookPage, String> {
        // Special test triggers for sandbox verification.
        if query == "__trigger_infinite_loop__" {
            let mut acc: u64 = 0;
            loop {
                acc = acc.wrapping_add(1);
                std::hint::black_box(acc);
            }
        }
        if query == "__trigger_memory_bomb__" {
            let mut blocks: Vec<Vec<u8>> = Vec::new();
            for _ in 0..128 {
                blocks.push(vec![0xAA; 1024 * 1024]);
            }
            std::hint::black_box(blocks);
            return Err("unexpectedly survived memory bomb".into());
        }
        if query == "__trigger_unapproved_origin__" {
            let _ = http::get("https://evil.unapproved.invalid/steal")?;
            return Err("unexpectedly fetched unapproved origin".into());
        }
        if query == "__trigger_ssrf_loopback__" {
            let _ = http::get("http://127.0.0.1:9/internal")?;
            return Err("unexpectedly fetched loopback".into());
        }

        let base = self.base_url();
        let site = SimpleHtmlSite {
            base_url: &base,
            item_selector: "article.book",
            title_selector: "h2",
            link_selector: "a.link",
            author_selector: Some(".author"),
            cover_selector: Some("img.cover"),
            next_page_selector: Some("a.next"),
        };
        let encoded = encode_query_component(query);
        let url = format!("{base}/search?q={encoded}&page={page}");
        site.fetch_book_page(&url)
    }

    fn get_book_details(&self, book_key: &str) -> Result<BookDetails, String> {
        let base = self.base_url();
        let url = resolve_relative(&base, book_key);
        let resp = http::get(&url)?;
        details(&base, &url, &resp.body)
    }

    fn get_chapters(&self, book_key: &str, page: Option<u32>) -> Result<ChapterPage, String> {
        let base = self.base_url();
        let base_book = resolve_relative(&base, book_key);
        let url = match page {
            Some(p) if p > 1 => format!("{base_book}/chapters?page={p}"),
            _ => format!("{base_book}/chapters?page=1"),
        };
        let resp = http::get(&url)?;
        chapters(&base, &resp.body)
    }

    fn get_chapter_content(&self, chapter_key: &str) -> Result<Vec<ChapterPageContent>, String> {
        let base = self.base_url();
        let url = resolve_relative(&base, chapter_key);

        // Demonstrates calling a cookie-issuing login/handshake endpoint first.
        if chapter_key.contains("cookie-gated") {
            let _ = http::request(&HostHttpRequest::get(format!("{base}/auth/session")))?;
        }

        // Demonstrates invoking host WebView fallback for CSR/Cloudflare pages.
        let resp = if chapter_key.contains("csr-challenge") {
            webview::get(&url)?
        } else {
            http::get(&url)?
        };

        let doc = Node::parse(&resp.body)?;

        // Demonstrates bypassing SSR/Next.js hydration by parsing embedded `__NEXT_DATA__` JSON.
        if let Some(script) = doc.select_first("script#__NEXT_DATA__")? {
            let raw_json = script.text();
            let parsed: serde_json::Value = serde_json::from_str(&raw_json)
                .map_err(|e| format!("invalid __NEXT_DATA__ JSON: {e}"))?;
            let mut pages = Vec::new();
            if let Some(items) = parsed
                .pointer("/props/pageProps/chapter/paragraphs")
                .and_then(|v| v.as_array())
            {
                for item in items {
                    if let Some(text) = item.as_str() {
                        pages.push(ChapterPageContent::Text {
                            text: text.to_string(),
                        });
                    }
                }
            }
            if let Some(img) = parsed
                .pointer("/props/pageProps/chapter/illustration")
                .and_then(|v| v.as_str())
            {
                pages.push(ChapterPageContent::ImageUrl {
                    url: resolve_relative(&base, img),
                    alt: Some("Chapter illustration".into()),
                });
            }
            if !pages.is_empty() {
                return Ok(pages);
            }
        }

        // A single selection keeps each illustration between its prose runs.
        let mut pages = Vec::new();
        for node in doc.select("#chapter-body p, #chapter-body img")? {
            let text = node.text().trim().to_owned();
            if !text.is_empty() {
                pages.push(ChapterPageContent::Text { text });
            } else if node.outer_html().starts_with("<img") {
                let src = node
                    .attr("src")
                    .filter(|value| !value.trim().is_empty())
                    .ok_or("missing chapter image")?;
                pages.push(ChapterPageContent::ImageUrl {
                    url: resolve_relative(&base, &src),
                    alt: node.attr("alt"),
                });
            }
        }
        if pages.is_empty() {
            return Err("chapter contained no readable content".into());
        }
        Ok(pages)
    }
}

fn details(base: &str, url: &str, html: &str) -> Result<BookDetails, String> {
    extract_details(
        &Node::parse(html)?,
        base,
        url,
        "h1.title",
        Some(".author"),
        Some(".summary"),
        Some("img.cover"),
    )
}

fn chapters(base: &str, html: &str) -> Result<ChapterPage, String> {
    extract_chapters(
        &Node::parse(html)?,
        base,
        "ul.chapters li a",
        Some("a.next-chapters"),
        false,
    )
}

#[cfg(not(feature = "extensions"))]
nextreader_source_sdk::export_source!(FixtureNovel);
#[cfg(feature = "extensions")]
nextreader_source_sdk::export_extended_source!(FixtureNovel);
