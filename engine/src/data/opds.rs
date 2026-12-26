//! Anonymous OPDS 1 Atom and OPDS 2 JSON catalogs. A page is never permission
//! to fetch another page or acquire a publication.
use super::{local, service_http};
use crate::domain::{OpdsEntry, OpdsPage};
use nextreader_source_host::policy::validate_public_https_url;
use roxmltree::Node;
use serde_json::Value;
use std::io::{self, Read, Seek};
use std::path::Path;
use url::Url;

const INVALID: &str = "opds.invalid";
const LIMIT: &str = "opds.limit";
const NETWORK: &str = "opds.network";
const MAX_PAGE: usize = 4 * 1024 * 1024;
const MAX_ENTRIES: usize = 1000;

fn address(raw: &str) -> Result<Url, String> {
    if raw.len() > 4096 || raw.chars().any(char::is_control) {
        return Err(INVALID.into());
    }
    validate_public_https_url(raw).map_err(|_| INVALID.into())
}

fn resolve(base: &Url, href: &str) -> Option<Url> {
    let href = href.trim();
    if href.is_empty() || href.len() > 4096 {
        return None;
    }
    address(base.join(href).ok()?.as_str()).ok()
}

fn fetch(raw: &str, accept: &str, limit: usize) -> Result<(Url, service_http::Response), String> {
    let mut url = address(raw)?;
    for _ in 0..=4 {
        let response = service_http::send("GET", url.as_str(), &[("Accept", accept)], None, limit)?;
        match response.status {
            200 => return Ok((url, response)),
            301 | 302 | 303 | 307 | 308 => {
                url = resolve(&url, response.location.as_deref().ok_or(INVALID)?)
                    .filter(|target| target.origin() == url.origin())
                    .ok_or(INVALID)?;
            }
            _ => return Err(NETWORK.into()),
        }
    }
    Err(NETWORK.into())
}

pub fn download(raw: &str, format: &str, title: &str) -> Result<local::Import, String> {
    let mime = match format {
        "epub" => "application/epub+zip",
        "cbz" => "application/vnd.comicbook+zip, application/x-cbz",
        "pdf" => "application/pdf",
        _ => return Err(INVALID.into()),
    };
    let limit = local::import_limit(format)?.min(128 * 1024 * 1024);
    let (_, mut response) = fetch(raw, mime, limit as usize)?;
    let mut file = tempfile::tempfile().map_err(|_| "opds.storage")?;
    let size = io::copy(&mut response.body, &mut file).map_err(service_http::stream_error)?;
    if size == 0 || size > limit || response.content_length.is_some_and(|n| n != size) {
        return Err(INVALID.into());
    }
    file.rewind().map_err(|_| "opds.storage")?;
    // Metadata only. Never open the catalog title as a path.
    let name: String = title
        .chars()
        .filter(|c| !c.is_control() && !matches!(c, '/' | '\\' | ':'))
        .take(180)
        .collect();
    let stem = if name.trim().is_empty() {
        "OPDS"
    } else {
        name.trim()
    };
    local::load_import_file(file, Path::new(&format!("{stem}.{format}")))
        .map_err(|_| INVALID.into())
}

pub fn browse(raw: &str) -> Result<OpdsPage, String> {
    let (base, mut response) = fetch(
        raw,
        "application/opds+json, application/atom+xml, application/json, application/xml",
        MAX_PAGE,
    )?;
    let mut text = String::new();
    response
        .body
        .read_to_string(&mut text)
        .map_err(service_http::stream_error)?;
    let text = text.trim_start_matches('\u{feff}').trim_start();
    if text.starts_with('{') {
        json_page(&base, &serde_json::from_str(text).map_err(|_| INVALID)?)
    } else {
        atom_page(&base, text)
    }
}

fn label(text: &str) -> String {
    text.trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(300)
        .collect()
}

fn format_for(mime: &str, rel: &str) -> Option<&'static str> {
    let mime = mime.split(';').next()?.trim().to_ascii_lowercase();
    let rel = rel
        .strip_prefix("https://")
        .or_else(|| rel.strip_prefix("http://"))
        .unwrap_or(rel);
    match (rel, mime.as_str()) {
        (
            "opds-spec.org/acquisition" | "opds-spec.org/acquisition/open-access",
            "application/epub+zip",
        ) => Some("epub"),
        (
            "opds-spec.org/acquisition" | "opds-spec.org/acquisition/open-access",
            "application/vnd.comicbook+zip" | "application/x-cbz",
        ) => Some("cbz"),
        (
            "opds-spec.org/acquisition" | "opds-spec.org/acquisition/open-access",
            "application/pdf",
        ) => Some("pdf"),
        (
            "" | "subsection" | "alternate" | "collection",
            "application/atom+xml" | "application/opds+json" | "application/opds-publication+json",
        ) => Some("browse"),
        _ => None,
    }
}

fn add(
    page: &mut OpdsPage,
    url: Url,
    title: &str,
    author: &str,
    format: &str,
) -> Result<(), String> {
    if page.entries.len() >= MAX_ENTRIES {
        return Err(LIMIT.into());
    }
    let host = url.origin().ascii_serialization();
    let title = label(title);
    page.entries.push(OpdsEntry {
        title: if title.is_empty() {
            host.clone()
        } else {
            title
        },
        author: label(author),
        url: url.into(),
        host,
        format: format.into(),
    });
    Ok(())
}

fn xml_base(parent: &Url, node: Node<'_, '_>) -> Option<Url> {
    match node.attribute(("http://www.w3.org/XML/1998/namespace", "base")) {
        Some(value) => resolve(parent, value),
        None => Some(parent.clone()),
    }
}

fn child_text(node: Node<'_, '_>, name: &str) -> String {
    node.children()
        .find(|n| n.tag_name().name() == name)
        .map(|n| {
            n.descendants()
                .filter(|t| t.is_text())
                .filter_map(|t| t.text())
                .flat_map(str::chars)
                .take(300)
                .collect()
        })
        .unwrap_or_default()
}

fn atom_page(base: &Url, text: &str) -> Result<OpdsPage, String> {
    let doc = roxmltree::Document::parse_with_options(
        text,
        roxmltree::ParsingOptions {
            nodes_limit: 80_000,
            allow_dtd: false,
            ..Default::default()
        },
    )
    .map_err(|_| INVALID)?;
    let root = doc.root_element();
    if !matches!(root.tag_name().name(), "feed" | "entry") {
        return Err(INVALID.into());
    }
    let base = xml_base(base, root).ok_or(INVALID)?;
    let mut page = OpdsPage {
        title: label(&child_text(root, "title")),
        entries: vec![],
        next: None,
    };
    for link in root
        .children()
        .filter(|n| n.tag_name().name() == "link" && n.attribute("rel") == Some("next"))
    {
        page.next = xml_base(&base, link)
            .and_then(|b| resolve(&b, link.attribute("href")?))
            .map(String::from);
        if page.next.is_some() {
            break;
        }
    }
    for item in std::iter::once(root)
        .chain(root.children())
        .filter(|n| n.tag_name().name() == "entry")
    {
        let Some(parent) = (if item == root {
            Some(base.clone())
        } else {
            xml_base(&base, item)
        }) else {
            continue;
        };
        let title = child_text(item, "title");
        let author = item
            .children()
            .filter(|n| n.tag_name().name() == "author")
            .take(8)
            .map(|n| child_text(n, "name"))
            .collect::<Vec<_>>()
            .join(", ");
        for link in item.children().filter(|n| n.tag_name().name() == "link") {
            if let Some(format) = format_for(
                link.attribute("type").unwrap_or_default(),
                link.attribute("rel").unwrap_or_default(),
            ) && let Some(url) =
                xml_base(&parent, link).and_then(|b| resolve(&b, link.attribute("href")?))
            {
                add(&mut page, url, &title, &author, format)?;
            }
        }
    }
    Ok(page)
}

fn list(value: &Value) -> &[Value] {
    value.as_array().map(Vec::as_slice).unwrap_or_default()
}

fn names(value: &Value) -> &[Value] {
    if value.is_array() {
        list(value)
    } else {
        std::slice::from_ref(value)
    }
}

fn text(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

fn json_page(base: &Url, root: &Value) -> Result<OpdsPage, String> {
    if !["navigation", "publications", "groups", "metadata"]
        .iter()
        .any(|k| root.get(*k).is_some())
    {
        return Err(INVALID.into());
    }
    let mut page = OpdsPage {
        title: label(text(&root["metadata"]["title"])),
        next: list(&root["links"])
            .iter()
            .filter(|link| names(&link["rel"]).iter().any(|r| r == "next"))
            .find_map(|link| resolve(base, text(&link["href"])))
            .map(String::from),
        entries: vec![],
    };
    for group in std::iter::once(root).chain(list(&root["groups"])) {
        for nav in list(&group["navigation"]) {
            if let Some(url) = resolve(base, text(&nav["href"])) {
                add(&mut page, url, text(&nav["title"]), "", "browse")?;
            }
        }
        let books = list(&group["publications"]);
        let books = if books.is_empty() {
            std::slice::from_ref(group)
        } else {
            books
        };
        for book in books {
            let metadata = &book["metadata"];
            if !metadata.is_object() {
                continue;
            }
            let author = names(&metadata["author"])
                .iter()
                .take(8)
                .map(|a| label(a.as_str().unwrap_or_else(|| text(&a["name"]))))
                .collect::<Vec<_>>()
                .join(", ");
            for link in list(&book["links"]) {
                if let Some(format) = names(&link["rel"])
                    .iter()
                    .find_map(|r| format_for(text(&link["type"]), text(r)))
                    && let Some(url) = resolve(base, text(&link["href"]))
                {
                    add(&mut page, url, text(&metadata["title"]), &author, format)?;
                }
            }
        }
    }
    Ok(page)
}
