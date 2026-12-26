//! Selection-only JSONPath and XPath. No scripts, external entities, external
//! documents, extensions, expression evaluation or unbounded recursion.
use super::{INVALID, LIMIT, MAX_MATCHES, MAX_TEXT, UNSUPPORTED};
use serde_json::Value;

const VISITS: usize = 96_000;
const STEPS: usize = 32;

fn push<T>(out: &mut Vec<T>, value: T) -> Result<(), String> {
    if out.len() >= MAX_MATCHES {
        return Err(LIMIT.into());
    }
    out.push(value);
    Ok(())
}

pub(super) fn json(source: &str, path: &str) -> Result<Value, String> {
    let source: Value = serde_json::from_str(source).map_err(|_| INVALID)?;
    let mut at = vec![&source];
    let mut rest = path.strip_prefix('$').ok_or(INVALID)?;
    let mut visits = 0;
    for _ in 0..STEPS {
        if rest.is_empty() {
            break;
        }
        let recursive = rest.starts_with("..");
        let (key, index) = if let Some(raw) = rest.strip_prefix('[') {
            let (field, next) = raw.split_once(']').ok_or(INVALID)?;
            rest = next;
            match field {
                "*" => ("*", None),
                _ if field.starts_with(['\'', '"'])
                    && field.len() >= 2
                    && field.as_bytes().first() == field.as_bytes().last() =>
                {
                    (&field[1..field.len() - 1], None)
                }
                _ => ("", Some(field.parse::<usize>().map_err(|_| UNSUPPORTED)?)),
            }
        } else {
            let raw = rest
                .strip_prefix(if recursive { ".." } else { "." })
                .ok_or(INVALID)?;
            let length = raw.find(['.', '[']).unwrap_or(raw.len());
            if length == 0 {
                return Err(INVALID.into());
            }
            rest = &raw[length..];
            (&raw[..length], None)
        };
        let mut next = Vec::new();
        for root in at {
            let mut queue = vec![root];
            while let Some(node) = queue.pop() {
                visits += 1;
                if visits > VISITS {
                    return Err(LIMIT.into());
                }
                match node {
                    Value::Array(values) => {
                        if let Some(i) = index {
                            if let Some(value) = values.get(i) {
                                push(&mut next, value)?;
                            }
                        } else if key == "*" {
                            for child in values {
                                push(&mut next, child)?;
                            }
                        }
                        if recursive {
                            if queue.len() + values.len() > VISITS {
                                return Err(LIMIT.into());
                            }
                            queue.extend(values.iter().rev());
                        }
                    }
                    Value::Object(fields) if index.is_none() => {
                        if key == "*" {
                            for child in fields.values() {
                                push(&mut next, child)?;
                            }
                        } else if let Some(child) = fields.get(key) {
                            push(&mut next, child)?;
                        }
                        if recursive {
                            if queue.len() + fields.len() > VISITS {
                                return Err(LIMIT.into());
                            }
                            queue.extend(fields.values());
                        }
                    }
                    _ => {}
                }
            }
        }
        at = next;
    }
    if !rest.is_empty() {
        return Err(LIMIT.into());
    }
    // Recursive selectors can return overlapping subtrees. Charge their
    // serialized bytes before copying them into the final response.
    let mut budget = MAX_TEXT;
    let mut rows = Vec::new();
    for row in at {
        let bytes = serde_json::to_vec(row).map_err(|_| INVALID)?;
        budget = budget.checked_sub(bytes.len()).ok_or(LIMIT)?;
        rows.push(row.clone());
    }
    Ok(Value::Array(rows))
}

fn predicate(node: roxmltree::Node<'_, '_>, test: &str, position: usize) -> Result<bool, String> {
    if let Some(attribute) = test.strip_prefix('@') {
        if let Some((name, value)) = attribute.split_once('=') {
            let value = value.trim();
            if value.len() < 2
                || !value.starts_with(['"', '\''])
                || value.as_bytes().first() != value.as_bytes().last()
            {
                return Err(INVALID.into());
            }
            return Ok(node.attribute(name.trim()) == Some(&value[1..value.len() - 1]));
        }
        return Ok(node.has_attribute(attribute));
    }
    let wanted = test.parse::<usize>().map_err(|_| UNSUPPORTED)?;
    if wanted == 0 {
        return Err(INVALID.into());
    }
    Ok(position == wanted)
}

// An OPDS acquisition relation is often a URI. Ignore slashes inside a
// quoted predicate while keeping the selector grammar deliberately small.
fn step_end(raw: &str) -> Result<usize, String> {
    let mut quote = None;
    for (offset, ch) in raw.char_indices() {
        if let Some(q) = quote {
            if ch == q {
                quote = None;
            }
        } else if matches!(ch, '\'' | '"') {
            quote = Some(ch);
        } else if ch == '/' {
            return Ok(offset);
        }
    }
    if quote.is_some() {
        return Err(INVALID.into());
    }
    Ok(raw.len())
}

struct XmlSelection<'a, 'input, 'path> {
    nodes: Vec<roxmltree::Node<'a, 'input>>,
    attr: Option<&'path str>,
}

fn select<'a, 'input, 'path>(
    start: roxmltree::Node<'a, 'input>,
    path: &'path str,
    visits: &mut usize,
) -> Result<XmlSelection<'a, 'input, 'path>, String> {
    if !path.starts_with('/') {
        return Err(INVALID.into());
    }
    let mut nodes = vec![start];
    let mut rest = path;
    let mut attr = None;
    for _ in 0..STEPS {
        if rest.is_empty() {
            break;
        }
        let recursive = rest.starts_with("//");
        let raw = rest
            .strip_prefix(if recursive { "//" } else { "/" })
            .ok_or(INVALID)?;
        let split = step_end(raw)?;
        let step = &raw[..split];
        rest = &raw[split..];
        if step == "text()" || step.starts_with('@') {
            if !rest.is_empty() || recursive {
                return Err(UNSUPPORTED.into());
            }
            attr = step.strip_prefix('@');
            break;
        }
        let (name, filter) = if let Some((name, tail)) = step.split_once('[') {
            (name, Some(tail.strip_suffix(']').ok_or(INVALID)?))
        } else {
            (step, None)
        };
        if name.is_empty() || name.contains(['(', ')', ':', ']']) {
            return Err(UNSUPPORTED.into());
        }
        let mut next = Vec::new();
        for parent in nodes {
            let mut position = 0;
            let candidates: Box<dyn Iterator<Item = _> + '_> = if recursive {
                Box::new(parent.descendants().skip(1))
            } else {
                Box::new(parent.children())
            };
            for node in candidates {
                *visits += 1;
                if *visits > VISITS {
                    return Err(LIMIT.into());
                }
                if !node.is_element() || (name != "*" && node.tag_name().name() != name) {
                    continue;
                }
                position += 1;
                if let Some(test) = filter
                    && !predicate(node, test, position)?
                {
                    continue;
                }
                push(&mut next, node)?;
            }
        }
        nodes = next;
    }
    if !rest.is_empty() {
        return Err(LIMIT.into());
    }
    Ok(XmlSelection { nodes, attr })
}

fn xml_value(
    node: roxmltree::Node<'_, '_>,
    attr: Option<&str>,
    visits: &mut usize,
    budget: &mut usize,
) -> Result<Value, String> {
    if let Some(key) = attr {
        let Some(value) = node.attribute(key) else {
            return Ok(Value::Null);
        };
        *budget = budget.checked_sub(value.len()).ok_or(LIMIT)?;
        return Ok(Value::String(value.to_owned()));
    }
    let mut content = String::new();
    for child in node.descendants() {
        *visits += 1;
        if *visits > VISITS {
            return Err(LIMIT.into());
        }
        if child.is_text() {
            let text = child.text().unwrap_or_default();
            *budget = budget.checked_sub(text.len()).ok_or(LIMIT)?;
            content.push_str(text);
        }
    }
    Ok(Value::String(content))
}

pub(super) fn xml(source: &str, path: &str, fields: Option<&Value>) -> Result<Value, String> {
    let doc = roxmltree::Document::parse_with_options(
        source,
        roxmltree::ParsingOptions {
            nodes_limit: 64_000,
            allow_dtd: false,
            ..Default::default()
        },
    )
    .map_err(|_| INVALID)?;
    let mut visits = 0;
    let selected = select(doc.root(), path, &mut visits)?;
    let mut budget = MAX_TEXT;
    let mut out = Vec::new();
    if let Some(fields) = fields {
        let fields = fields.as_array().ok_or(INVALID)?;
        if selected.attr.is_some() || !(1..=24).contains(&fields.len()) {
            return Err(INVALID.into());
        }
        let paths = fields
            .iter()
            .map(|field| {
                let raw = field.as_str().ok_or(INVALID)?;
                if raw.is_empty() || raw.len() > 512 || raw.starts_with('/') {
                    return Err(INVALID);
                }
                Ok(format!("/{raw}"))
            })
            .collect::<Result<Vec<_>, _>>()?;
        for entry in selected.nodes {
            let mut row = Vec::with_capacity(paths.len());
            for field in &paths {
                let field = select(entry, field, &mut visits)?;
                row.push(if let Some(node) = field.nodes.first() {
                    xml_value(*node, field.attr, &mut visits, &mut budget)?
                } else {
                    Value::Null
                });
            }
            out.push(Value::Array(row));
        }
    } else {
        for node in selected.nodes {
            let value = xml_value(node, selected.attr, &mut visits, &mut budget)?;
            if !value.is_null() {
                out.push(value);
            }
        }
    }
    Ok(Value::Array(out))
}
