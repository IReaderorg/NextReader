//! Offline author commands. Only the original live commands accept network grants.
mod compare;
mod extractor;
mod manifest;
mod probe;
mod replay;
mod selector;
mod target;
mod workspace;

use omnira_source_host::protocol::ABI_VERSION;
use omnira_source_host::repository::{is_valid_source_id, read_module};
use serde_json::json;
use std::collections::BTreeMap;
use std::fs::File;
use std::io::Read;
use std::path::Path;

type Result<T> = std::result::Result<T, &'static str>;
const USAGE: &str = "invalid arguments. See omnira-source --help";
const COMMANDS: &[&str] = &[
    "new",
    "build",
    "test",
    "inspect",
    "compare",
    "run",
    "package",
    "validate",
    "selector",
    "docs",
    "popular",
    "search",
    "details",
    "chapters",
    "chapter",
    "probe",
    "extractor",
];

pub(super) fn dispatch(args: &[String]) -> Option<Result<()>> {
    let (command, rest) = args.split_first()?;
    match command.as_str() {
        "--help" | "-h" | "help" => {
            super::usage();
            Some(Ok(()))
        }
        "--version" | "-V" => {
            let version = env!("CARGO_PKG_VERSION");
            match rest {
                [] => println!("omnira-source {version}"),
                [flag] if flag == "--json" => println!(
                    "{}",
                    json!({
                        "name":"omnira-source","version":version,"protocol":1,
                        "abi":ABI_VERSION,"commands":COMMANDS,"packageVariants":1,
                        "hostContracts": omnira_source_host::capabilities::SUPPORTED.iter()
                            .map(|(id, version)| json!({
                                "id": id, "version": version,
                                "requires":omnira_source_host::capabilities::prerequisites(id, *version)
                                    .iter().map(|(name, v)| json!({"id":name,"version":v})).collect::<Vec<_>>(),
                            }))
                            .collect::<Vec<_>>(),
                    })
                ),
                _ => return Some(Err(USAGE)),
            }
            Some(Ok(()))
        }
        "popular" | "search" | "details" | "chapters" | "chapter" => None,
        _ => Some(execute(command, rest)),
    }
}

struct Options<'a> {
    args: Vec<&'a str>,
    flags: BTreeMap<&'a str, &'a str>,
}

impl<'a> Options<'a> {
    fn parse(input: &'a [String], allowed: &[&str]) -> Result<Self> {
        let mut args = Vec::new();
        let mut flags = BTreeMap::new();
        let mut input = input.iter().map(String::as_str);
        while let Some(token) = input.next() {
            if token == "--" {
                args.extend(input);
                break;
            }
            if !token.starts_with("--") {
                args.push(token);
                continue;
            }
            if !allowed.contains(&token) {
                return Err(USAGE);
            }
            let value = match token {
                "--watch" | "--trace" | "--nsfw" | "--preview" | "--live" | "--chain" => "",
                _ => input
                    .next()
                    .filter(|v| !v.is_empty() && !v.starts_with("--"))
                    .ok_or(USAGE)?,
            };
            if flags.insert(token, value).is_some() {
                return Err(USAGE);
            }
        }
        for key in ["--source", "--previous-source"] {
            if flags.get(key).is_some_and(|id| !is_valid_source_id(id)) {
                return Err("invalid source ID");
            }
        }
        Ok(Self { args, flags })
    }

    fn get(&self, key: &str) -> Option<&'a str> {
        self.flags.get(key).copied()
    }

    fn single(&self) -> Result<&'a str> {
        match self.args.as_slice() {
            [value] if !value.is_empty() => Ok(*value),
            _ => Err(USAGE),
        }
    }
}

fn execute(command: &str, rest: &[String]) -> Result<()> {
    let allowed: &[&str] = match command {
        "new" => &["--template", "--nsfw", "--category", "--supported-types"],
        "build" | "run" | "test" => &["--source", "--cases", "--case", "--trace", "--watch"],
        "docs" => &["--source"],
        "extractor" => &["--source", "--modules", "--chain"],
        "probe" => &[
            "--source",
            "--catalog-origins",
            "--listing",
            "--query",
            "--page",
            "--work",
            "--provider-origin",
            "--season",
            "--episode",
            "--media-origin",
            "--part-key",
            "--caption",
            "--redirect-origins",
            "--modules",
            "--extractor-origins",
            "--live",
        ],
        "inspect" => &["--source", "--target-host"],
        "compare" => &["--source", "--previous-source", "--cases", "--case"],
        "selector" => &["--attr", "--preview"],
        "validate" => &[
            "--source",
            "--index",
            "--repo-url",
            "--public-key",
            "--signature",
            "--target-host",
        ],
        "package" => &[
            "--source",
            "--out",
            "--index",
            "--repo-url",
            "--public-key",
            "--signature",
        ],
        _ => return Err(USAGE),
    };
    let options = Options::parse(rest, allowed)?;
    match command {
        "new" => workspace::scaffold(&options),
        "extractor" => extractor::run(&options),
        "probe" => probe::run(&options),
        "build" => workspace::build(&options),
        "selector" => selector::run(&options),
        "compare" => compare::run(&options),
        "test" | "run" => {
            let path = options.single()?;
            let cases = options.get("--cases");
            if cases.is_none() && options.get("--case").is_some() {
                return Err("--case requires --cases FILE");
            }
            let mut paths = vec![path];
            paths.extend(cases);
            workspace::watch(&paths, options.get("--watch").is_some(), || {
                replay::run(&module(path)?, &options, command == "test")
            })
        }
        _ => manifest::run(command, &options),
    }
}

fn module(path: &str) -> Result<Vec<u8>> {
    read_module(Path::new(path)).map_err(|error| match error.as_str() {
        "registry.limit" => "module exceeds the size limit",
        _ => "cannot read the local module",
    })
}

fn read(path: &Path, limit: u64) -> Result<Vec<u8>> {
    let file = File::open(path).map_err(|_| "cannot open the input file")?;
    let info = file.metadata().map_err(|_| "cannot read the input file")?;
    if !info.is_file() || info.len() > limit {
        return Err("expected a regular file within the size limit");
    }
    let mut bytes = Vec::with_capacity(info.len() as usize);
    file.take(limit + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| "cannot read the input file")?;
    if bytes.len() as u64 > limit {
        return Err("input exceeds the size limit");
    }
    Ok(bytes)
}
