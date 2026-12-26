use super::{Options, Result, USAGE, read};
use nextreader_source_host::html::HtmlTable;
use nextreader_source_host::runtime::sha256_hex;
use serde_json::json;
use std::io::{self, BufRead, IsTerminal, Read, Write};
use std::path::Path;

const BAD: &str = "invalid or overly broad CSS selector. Narrow the selector and try again";

pub(super) fn run(options: &Options<'_>) -> Result<()> {
    let (path, selector) = match options.args.as_slice() {
        [path] => (*path, None),
        [path, selector] => (*path, Some(*selector)),
        _ => return Err(USAGE),
    };
    let attr = options.get("--attr");
    if attr.is_some_and(|name| {
        name.len() > 128
            || !name
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b':' | b'_'))
    }) {
        return Err("invalid HTML attribute name");
    }
    let preview = options.get("--preview").is_some();
    let input = String::from_utf8(read(Path::new(path), 4 * 1024 * 1024)?)
        .map_err(|_| "provide a UTF-8 HTML file")?;
    let mut table = HtmlTable::new();
    let document = table
        .parse(&input)
        .map_err(|_| "cannot parse this document within the host limits")?;
    let mut inspect = |css: &str| {
        if css.chars().any(char::is_control) {
            return Err(BAD);
        }
        let handles = table.select(document, css).map_err(|_| BAD)?;
        let count = handles.len();
        let samples = handles
            .iter()
            .take(20)
            .map(|id| {
                let item = match attr {
                    Some(name) => table.attr(*id, name),
                    None => table.text(*id).map(Some),
                }
                .map_err(|_| BAD)?;
                let Some(value) = item else {
                    return Ok(json!({"present":false}));
                };
                let mut field = json!({
                    "present":true,"bytes":value.len(),"sha256":sha256_hex(value.as_bytes()),
                });
                if preview && let Some(text) = sample(&value, attr) {
                    field["sample"] = text.into();
                }
                Ok(field)
            })
            .collect::<Result<Vec<_>>>();
        for id in handles {
            table.drop_handle(id);
        }
        println!("{}", json!({"matches":count, "samples":samples?}));
        Ok(())
    };
    if let Some(css) = selector {
        return inspect(css);
    }

    let mut stdin = io::stdin().lock();
    let terminal = stdin.is_terminal();
    loop {
        if terminal {
            eprint!("CSS (:quit to leave)> ");
            io::stderr().flush().map_err(|_| "cannot show prompt")?;
        }
        let mut line = String::new();
        let len = stdin
            .by_ref()
            .take(1027)
            .read_line(&mut line)
            .map_err(|_| "cannot read a UTF-8 selector")?;
        if len == 0 || line.trim() == ":quit" {
            return Ok(());
        }
        if len > 1026 {
            return Err("CSS selector exceeds 1024 bytes");
        }
        let css = line.trim();
        if !css.is_empty()
            && let Err(error) = inspect(css)
        {
            if !terminal {
                return Err(error);
            }
            eprintln!("error: {error}");
        }
    }
}

// Samples require an explicit request and synthetic local text. Attributes
// carrying URLs, hidden form values or arbitrary data remain fingerprints.
fn sample(value: &str, attr: Option<&str>) -> Option<String> {
    if !matches!(attr, None | Some("title" | "alt" | "aria-label" | "class")) || value.len() > 320 {
        return None;
    }
    let lower = value.to_ascii_lowercase();
    if value.contains(['=', '?', '#', '@', '<', '>', '/', '\\'])
        || [
            "token",
            "authorization",
            "password",
            "bearer",
            "cookie",
            "secret",
            "api_key",
        ]
        .iter()
        .any(|key| lower.contains(*key))
        || value
            .split_whitespace()
            .any(|word| word.len() > 48 && word.is_ascii())
    {
        return None;
    }
    let text = value.split_whitespace().collect::<Vec<_>>().join(" ");
    Some(
        text.chars()
            .filter(|c| {
                !c.is_control() && !matches!(*c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
            })
            .take(80)
            .collect(),
    )
}
