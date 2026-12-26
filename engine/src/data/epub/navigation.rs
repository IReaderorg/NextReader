//! Optional chapter labels. Never follow a TOC link or use its reading order.
use super::{
    Archive, MAX_CHAPTERS, MAX_HEADING, MIB, detail_label, has_base, normalized_title, resolve, xml,
};
use roxmltree::Node;
use std::collections::HashMap;

const XHTML: &str = "http://www.w3.org/1999/xhtml";
const NCX: &str = "http://www.daisy.org/z3986/2005/ncx/";
const EPUB: &str = "http://www.idpf.org/2007/ops";

fn only<T>(mut nodes: impl Iterator<Item = T>) -> Option<T> {
    let node = nodes.next()?;
    nodes.next().is_none().then_some(node)
}

fn child<'a, 'i>(node: Node<'a, 'i>, name: &str) -> Option<Node<'a, 'i>> {
    let item = only(node.children().filter(|n| n.has_tag_name(name)))?;
    (item.tag_name().namespace() == node.tag_name().namespace()).then_some(item)
}

fn label(node: Node<'_, '_>) -> Option<String> {
    let mut text = String::new();
    for n in node.descendants() {
        if n.is_text() {
            let value = n.text()?;
            if text.len() + value.len() > MAX_HEADING {
                return None;
            }
            text.push_str(value);
        } else if n.is_element()
            && (n.attribute("hidden").is_some()
                || n.tag_name().namespace() != node.tag_name().namespace()
                || n != node
                    && !matches!(n.tag_name().name(), "span" | "b" | "i" | "em" | "strong"))
        {
            return None;
        }
    }
    let text = normalized_title(&text);
    detail_label(&text, MAX_HEADING)?;
    Some(text)
}

fn whole(href: &str) -> bool {
    !href.is_empty()
        && href == href.trim()
        && !href.contains(['?', '#'])
        && !href.chars().any(char::is_control)
}

pub(super) fn read(
    archive: &mut Archive<'_>,
    package: &str,
    manifest: Node<'_, '_>,
    spine: Node<'_, '_>,
    unnamed: &[(usize, &str)],
) -> Option<HashMap<usize, Option<String>>> {
    let root = manifest.parent_element()?;
    let ns = root.tag_name().namespace();
    if root.parent_element().is_some()
        || !root.has_tag_name("package")
        || !matches!(ns, None | Some("http://www.idpf.org/2007/opf"))
        || child(root, "manifest")? != manifest
        || child(root, "spine")? != spine
        || root.descendants().any(has_base)
        || spine
            .children()
            .any(|n| n.has_tag_name("itemref") && n.tag_name().namespace() != ns)
    {
        return None;
    }
    let items = || manifest.children().filter(|n| n.has_tag_name("item"));
    let mut nav = items().filter(|n| {
        n.attribute("properties")
            .is_some_and(|p| p.split_whitespace().any(|s| s == "nav"))
    });
    // An explicit EPUB 3 navigation document takes precedence over its NCX
    // compatibility copy. Never guess a filename or try a second resource.
    let (entry, html) = if let Some(item) = nav.next() {
        if nav.next().is_some() || item.attribute("media-type")? != "application/xhtml+xml" {
            return None;
        }
        (item, true)
    } else {
        let toc = spine.attribute("toc")?;
        let item = only(items().filter(|n| n.attribute("id") == Some(toc)))?;
        if item.attribute("media-type")? != "application/x-dtbncx+xml" {
            return None;
        }
        (item, false)
    };
    let href = entry.attribute("href")?;
    let path = resolve(package, href).ok()?;
    if !whole(href)
        || !whole(&path)
        || entry.tag_name().namespace() != ns
        || entry.attribute("id")?.trim().is_empty()
    {
        return None;
    }

    // Bound paths after resolution as a long package prefix may repeat.
    let ids: HashMap<_, _> = unnamed.iter().map(|&(i, id)| (id, i)).collect();
    if ids.len() != unnamed.len() {
        return None;
    }
    let mut targets = HashMap::new();
    let mut budget = 2 * MIB;
    for item in items() {
        let Some(href) = item.attribute("href") else {
            continue;
        };
        let Ok(file) = resolve(package, href) else {
            continue;
        };
        budget = budget.checked_sub(file.len())?;
        if file == path && item != entry {
            return None;
        }
        let index = item
            .attribute("id")
            .and_then(|id| ids.get(id))
            .copied()
            .filter(|_| {
                item != entry
                    && item.tag_name().namespace() == ns
                    && whole(href)
                    && whole(&file)
                    && matches!(
                        item.attribute("media-type"),
                        None | Some("application/xhtml+xml" | "text/html")
                    )
            });
        targets
            .entry(file)
            .and_modify(|v| *v = None)
            .or_insert(index);
    }
    if !targets.values().any(Option::is_some) {
        return None;
    }

    let source = archive.text(&path, 512 * 1024).ok()?;
    let document = xml(&source).ok()?;
    let root = document.root_element();
    let ns = root.tag_name().namespace();
    if document
        .descendants()
        .any(|n| has_base(n) || n.has_tag_name("base"))
    {
        return None;
    }
    let (toc, tag) = if html && root.has_tag_name("html") && matches!(ns, None | Some(XHTML)) {
        let toc = only(child(root, "body")?.descendants().filter(|n| {
            n.has_tag_name("nav")
                && n.attribute((EPUB, "type"))
                    .is_some_and(|v| v.split_whitespace().any(|s| s == "toc"))
        }))?;
        (toc, "a")
    } else if !html && root.has_tag_name("ncx") && matches!(ns, None | Some(NCX)) {
        (child(root, "navMap")?, "navPoint")
    } else {
        return None;
    };
    if toc.tag_name().namespace() != ns {
        return None;
    }
    let mut labels = HashMap::new();
    for (count, node) in toc
        .descendants()
        .filter(|n| n.has_tag_name(tag))
        .enumerate()
    {
        if count >= MAX_CHAPTERS || node.tag_name().namespace() != ns {
            return None;
        }
        let (href, title) = if html {
            (node.attribute("href")?, Some(node))
        } else {
            (
                child(node, "content")?.attribute("src")?,
                child(node, "navLabel").and_then(|n| child(n, "text")),
            )
        };
        let Ok(file) = resolve(&path, href) else {
            continue;
        };
        budget = budget.checked_sub(file.len())?;
        let Some(&Some(index)) = targets.get(&file) else {
            continue;
        };
        // A subsection or conflicting label makes this particular resource
        // ambiguous, regardless of which link appeared first.
        let title = title.filter(|_| whole(href)).and_then(label);
        labels
            .entry(index)
            .and_modify(|prior| {
                if *prior != title {
                    *prior = None;
                }
            })
            .or_insert(title);
    }
    Some(labels)
}
