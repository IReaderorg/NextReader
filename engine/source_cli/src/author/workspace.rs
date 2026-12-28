use super::{Options, Result, USAGE, read};
use omnira_source_host::policy::{NetworkPolicy, validate_public_https_url};
use omnira_source_host::protocol::ABI_VERSION;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::fs::{self, File, Metadata};
use std::io::{BufRead, BufReader, ErrorKind, Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant, SystemTime};

mod build_watch;

const ROOT: &str = "run this command from the root of a trusted omnira-sources checkout";
const TEMPLATE: &str = "missing or incompatible source template in tools/templates";
const CREATE: &str = "could not create the new source. Check workspace access and existing files";
const EXISTS: &str = "the source directory already exists. No files replaced";
const CATEGORIES: [&str; 8] = [
    "novels",
    "manga",
    "video/movies",
    "video/series",
    "video/anime",
    "video/multi",
    "audio",
    "universal",
];
const TYPES: [&str; 8] = [
    "novel", "manga", "manhwa", "manhua", "movie", "series", "anime", "audio",
];

fn linked(info: &Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        // Reject junctions and other reparse points, too.
        if info.file_attributes() & 0x400 != 0 {
            return true;
        }
    }
    info.is_symlink()
}

fn require(path: &Path, directory: bool) -> Result<()> {
    let info = path.symlink_metadata().map_err(|_| ROOT)?;
    if linked(&info)
        || if directory {
            !info.is_dir()
        } else {
            !info.is_file()
        }
    {
        return Err(ROOT);
    }
    Ok(())
}

fn workspace() -> Result<()> {
    require(Path::new("sources"), true)?;
    require(Path::new("Cargo.toml"), false)?;
    // Older checkouts vendor the SDK. A linked or incomplete SDK must never
    // fall through to the layout that pins the registry crate in Cargo.lock.
    match Path::new("sdk").symlink_metadata() {
        Ok(_) => {
            require(Path::new("sdk"), true)?;
            require(Path::new("sdk/Cargo.toml"), false)
        }
        Err(error) if error.kind() == ErrorKind::NotFound => {
            require(Path::new("tools"), true)?;
            require(Path::new("tools/cli.toml"), false)?;
            require(Path::new("Cargo.lock"), false)
        }
        Err(_) => Err(ROOT),
    }
}

fn reserved(value: &str) -> bool {
    matches!(value, "con" | "aux" | "prn" | "nul")
        || ["com", "lpt"].iter().any(|prefix| {
            value
                .strip_prefix(*prefix)
                .is_some_and(|s| s.len() == 1 && s.as_bytes()[0].is_ascii_digit())
        })
}

fn template(kind: &str, values: [(&str, &str); 5]) -> Result<String> {
    if !matches!(kind, "direct" | "simple_html") {
        return Err("select --template direct or --template simple_html");
    }
    for directory in ["tools", "tools/templates"] {
        require(Path::new(directory), true).map_err(|_| TEMPLATE)?;
    }
    if kind == "simple_html" {
        for directory in ["templates", "templates/simple_html"] {
            require(Path::new(directory), true).map_err(|_| TEMPLATE)?;
        }
        require(Path::new("templates/simple_html/Cargo.toml"), false).map_err(|_| TEMPLATE)?;
    }
    let file = Path::new("tools/templates").join(format!("{kind}.rs.in"));
    require(&file, false).map_err(|_| TEMPLATE)?;
    let source = String::from_utf8(read(&file, 128 * 1024)?).map_err(|_| TEMPLATE)?;
    // Match only the original bytes. Placeholder-looking display names stay literal.
    let mut remaining = source.as_str();
    let mut used = [false; 5];
    let mut output = String::with_capacity(source.len());
    while let Some(index) = remaining.find('@') {
        output.push_str(&remaining[..index]);
        remaining = &remaining[index..];
        if let Some((i, (token, value))) = values
            .iter()
            .enumerate()
            .find(|(_, (token, _))| remaining.starts_with(*token))
        {
            output.push_str(value);
            used[i] = true;
            remaining = &remaining[token.len()..];
        } else {
            output.push('@');
            remaining = &remaining[1..];
        }
        if output.len() + remaining.len() > 256 * 1024 {
            return Err(TEMPLATE);
        }
    }
    if used.contains(&false) {
        return Err(TEMPLATE);
    }
    output.push_str(remaining);
    Ok(output)
}

fn create(path: &Path, text: &str) -> Result<()> {
    let mut file = File::create_new(path).map_err(|_| CREATE)?;
    file.write_all(text.as_bytes())
        .and_then(|_| file.sync_all())
        .map_err(|_| CREATE)
}

fn supported_types(value: Option<&str>) -> Result<String> {
    let Some(value) = value else {
        return Ok(String::new());
    };
    let mut types = Vec::new();
    for token in value.split(',') {
        if !TYPES.contains(&token) || types.contains(&token) {
            return Err("use distinct comma-separated --supported-types from omnira-source --help");
        }
        types.push(token);
    }
    Ok(format!("supported_types = {}\n", json!(types)))
}

// Category is deliberately absent from the source ID and package name.
// Protect existing language/slug pairs in both the old and typed layouts.
fn reserve_source(category: &str, lang: &str, slug: &str) -> Result<PathBuf> {
    'layout: for layout in std::iter::once("").chain(CATEGORIES) {
        let mut path = PathBuf::from("sources");
        for part in layout.split_terminator('/').chain([lang, slug]) {
            path.push(part);
            match path.symlink_metadata() {
                Err(e) if e.kind() == ErrorKind::NotFound => continue 'layout,
                Ok(info) if info.is_dir() && !linked(&info) => {}
                _ => return Err(ROOT),
            }
        }
        return Err(EXISTS);
    }

    // Create one level at a time so an existing symlink or Windows junction
    // cannot redirect a nested category outside the checkout.
    let mut path = PathBuf::from("sources");
    for part in category.split('/').chain([lang]) {
        path.push(part);
        match fs::create_dir(&path) {
            Ok(()) => {}
            Err(e) if e.kind() == ErrorKind::AlreadyExists => require(&path, true)?,
            Err(_) => return Err(CREATE),
        }
    }
    path.push(slug);
    fs::create_dir(&path).map_err(|e| match e.kind() {
        ErrorKind::AlreadyExists => EXISTS,
        _ => CREATE,
    })?;
    Ok(path)
}

pub(super) fn scaffold(options: &Options<'_>) -> Result<()> {
    let [lang, slug, name, origin] = options.args.as_slice() else {
        return Err(USAGE);
    };
    let (lang, slug) = (lang.to_ascii_lowercase(), slug.to_ascii_lowercase());
    if !(2..=3).contains(&lang.len())
        || !lang.bytes().all(|b| b.is_ascii_lowercase())
        || reserved(&lang)
        || !(2..=41).contains(&slug.len())
        || !slug.as_bytes()[0].is_ascii_lowercase()
        || reserved(&slug)
        || !slug
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_')
    {
        return Err(
            "use a 2–3 letter language and a 2–41 character slug beginning with a letter, using a-z, digits or _",
        );
    }
    if name.is_empty() || name.trim() != *name || name.len() > 120 || name.chars().any(|c| {
        c.is_control() || matches!(c, '\u{061c}' | '\u{200e}' | '\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}')
    }) {
        return Err("choose a nonempty display name up to 120 bytes without control characters");
    }
    let canonical = validate_public_https_url(origin)
        .and_then(|url| NetworkPolicy::canonical_origin(&url))
        .map_err(|_| "provide a public HTTPS origin")?;
    if canonical != *origin {
        return Err(
            "use a canonical https://host[:port] origin without a trailing slash, credentials, query or path",
        );
    }

    let category = options.get("--category").unwrap_or("novels");
    if !CATEGORIES.contains(&category) {
        return Err("choose a --category listed by omnira-source --help");
    }
    let types = supported_types(options.get("--supported-types"))?;
    workspace()?;
    let kind = options.get("--template").unwrap_or("simple_html");
    let id = format!("org.omnira.{lang}.{slug}");
    let package = format!("source_{lang}_{slug}");
    let nsfw = options.get("--nsfw").is_some();
    let code = template(
        kind,
        [
            ("@ID@", &json!(id).to_string()),
            ("@NAME@", &json!(name).to_string()),
            ("@LANG@", &json!(lang).to_string()),
            ("@ORIGIN@", &json!(origin).to_string()),
            ("@NSFW@", if nsfw { "true" } else { "false" }),
        ],
    )?;
    let metadata = format!(
        "id = {}\nname = {}\nlang = {}\n{types}version = 1\nabi = {ABI_VERSION}\nnsfw = {nsfw}\norigins = [{}]\ncover_origins = []\ndescription = \"\"\n",
        json!(id),
        json!(name),
        json!(lang),
        json!(origin),
    );
    let directory = reserve_source(category, &lang, &slug)?;
    let dependency = if kind == "simple_html" {
        let root = "../".repeat(directory.components().count());
        format!("omnira_template_simple_html = {{ path = \"{root}templates/simple_html\" }}\n")
    } else {
        String::new()
    };
    let cargo = format!(
        "[package]\nname = \"{package}\"\nversion = \"1.0.0\"\nedition.workspace = true\nlicense.workspace = true\npublish = false\n\n[lib]\ncrate-type = [\"cdylib\"]\n\n[dependencies]\nomnira_source_sdk.workspace = true\n{dependency}\n[lints]\nworkspace = true\n"
    );
    fs::create_dir(directory.join("src")).map_err(|_| CREATE)?;
    create(&directory.join("src/lib.rs"), &code)?;
    create(&directory.join("source.toml"), &metadata)?;
    create(&directory.join("Cargo.toml"), &cargo)?;
    println!("{}", json!({"id":id,"package":package,"template":kind}));
    eprintln!(
        "If the package is not already covered, add \"sources/{category}/{lang}/{slug}\" to the members array in [workspace] in Cargo.toml.\nThen refresh Cargo.lock with cargo metadata --offline --format-version 1"
    );
    Ok(())
}

pub(super) fn build(options: &Options<'_>) -> Result<()> {
    workspace()?;
    let package = options.single()?;
    if package.len() > 96
        || !package.as_bytes()[0].is_ascii_alphabetic()
        || !package
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
    {
        return Err("provide a Cargo package name from this source workspace");
    }
    let cases = options.get("--cases");
    if cases.is_none()
        && ["--source", "--case", "--trace"]
            .iter()
            .any(|flag| options.get(flag).is_some())
    {
        return Err("build requires --cases FILE for replay options");
    }
    let compile = || {
        let mut cargo = Command::new("cargo")
            .args([
                "build",
                "--locked",
                "--offline",
                "--release",
                "--target",
                "wasm32-unknown-unknown",
                "--package",
                package,
                "--message-format=json-render-diagnostics",
            ])
            .stdout(Stdio::piped())
            .spawn()
            .map_err(|_| "install Cargo and the wasm32-unknown-unknown target on PATH")?;
        let output = cargo.stdout.take().ok_or("cannot read Cargo output")?;
        let artifact = built_module(BufReader::new(output), package);
        if artifact.is_err() {
            let _ = cargo.kill();
        }
        let status = cargo.wait().map_err(|_| "cannot wait for Cargo")?;
        if !status.success() {
            return Err("locked, offline WASM build failed. See the Cargo diagnostics above");
        }
        let artifact =
            artifact?.ok_or("Cargo reported no matching WASM cdylib for this package")?;
        let bytes = super::module(&artifact)?;
        println!(
            "{}",
            json!({
                "built":package,"target":"wasm32-unknown-unknown","profile":"release",
                "bytes":bytes.len(),"sha256":omnira_source_host::runtime::sha256_hex(&bytes),
            })
        );
        if cases.is_some() {
            super::replay::run(&bytes, options, true)?;
        }
        Ok(())
    };
    if options.get("--watch").is_some() {
        build_watch::run(package, cases, compile)
    } else {
        compile()
    }
}

// Cargo's artifact respects both an explicit target directory and workspace
// configuration. A failed build never falls back to a previous .wasm on disk.
fn built_module(mut stream: impl BufRead, package: &str) -> Result<Option<String>> {
    let problem = "Cargo returned invalid or excessive artifact metadata";
    let name = package.replace('-', "_");
    let mut result = None;
    let mut line = Vec::new();
    let mut remaining = 16 * 1024 * 1024usize;
    loop {
        line.clear();
        let len = stream
            .by_ref()
            .take(1024 * 1024 + 1)
            .read_until(b'\n', &mut line)
            .map_err(|_| problem)?;
        if len == 0 {
            return Ok(result);
        }
        remaining = remaining.checked_sub(len).ok_or(problem)?;
        if len > 1024 * 1024 {
            return Err(problem);
        }
        let message: Value = serde_json::from_slice(&line).map_err(|_| problem)?;
        if message["reason"] != "compiler-artifact"
            || message["target"]["name"] != name
            || !message["target"]["crate_types"]
                .as_array()
                .is_some_and(|types| types.iter().any(|kind| kind == "cdylib"))
        {
            continue;
        }
        for path in message["filenames"]
            .as_array()
            .ok_or(problem)?
            .iter()
            .filter_map(Value::as_str)
        {
            if path.ends_with(".wasm") && result.replace(path.to_owned()).is_some() {
                return Err("multiple WASM files returned for this package");
            }
        }
    }
}

// A replace-on-save editor can preserve both the byte length and mtime.
// File identity catches replacements without hashing the tree on every tick.
type Snapshot = BTreeMap<PathBuf, (SystemTime, u64, u64)>;

fn identity(info: &Metadata) -> u64 {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        info.ino()
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        info.creation_time()
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = info;
        0
    }
}

fn collect(path: &Path, depth: u8, budget: &mut usize, output: &mut Snapshot) -> Result<()> {
    let problem = "cannot watch this input. Use local files and a smaller workspace";
    *budget = budget.checked_sub(1).ok_or(problem)?;
    let info = match path.symlink_metadata() {
        Ok(value) => value,
        Err(error) if error.kind() == ErrorKind::NotFound => return Ok(()),
        Err(_) => return Err(problem),
    };
    if linked(&info) {
        return Err(problem);
    }
    if info.is_file() {
        if depth == 0
            || matches!(
                path.extension().and_then(|s| s.to_str()),
                Some("rs" | "toml" | "lock")
            )
        {
            output.insert(
                path.to_owned(),
                (
                    info.modified().map_err(|_| problem)?,
                    info.len(),
                    identity(&info),
                ),
            );
        }
    } else if info.is_dir() {
        if depth >= 16 {
            return Err(problem);
        }
        for entry in path.read_dir().map_err(|_| problem)? {
            let item = entry.map_err(|_| problem)?;
            if item.file_name() != "target" && item.file_name() != ".git" {
                collect(&item.path(), depth + 1, budget, output)?;
            }
        }
    }
    Ok(())
}

pub(super) fn watch(paths: &[&str], enabled: bool, action: impl Fn() -> Result<()>) -> Result<()> {
    if !enabled {
        return action();
    }
    let snapshot = || {
        let mut files = Snapshot::new();
        let mut budget = 8192;
        for path in paths {
            collect(Path::new(path), 0, &mut budget, &mut files)?;
        }
        Ok::<_, &'static str>(files)
    };
    let mut previous = snapshot()?;
    eprintln!("Watching for local changes. Press Ctrl+C to stop.");
    loop {
        if let Err(message) = action() {
            eprintln!("error: {message}");
        }
        previous = settled(&previous, snapshot, None)?;
    }
}

// Keep the pre-build snapshot so edits made while Cargo runs are not lost.
// Wait for one quiet tick after a write, including atomic file replacement.
fn settled(
    previous: &Snapshot,
    snapshot: impl Fn() -> Result<Snapshot>,
    retry: Option<Duration>,
) -> Result<Snapshot> {
    let start = Instant::now();
    let mut candidate = None;
    loop {
        std::thread::sleep(Duration::from_millis(450));
        let files = snapshot()?;
        if candidate.as_ref() == Some(&files) {
            return Ok(files);
        }
        if candidate.is_some() || &files != previous {
            candidate = Some(files);
        } else if retry.is_some_and(|delay| start.elapsed() >= delay) {
            return Ok(files);
        }
    }
}
