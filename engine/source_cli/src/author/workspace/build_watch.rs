//! Resolve one source's local build inputs only for build --watch. Never
//! follow a path supplied by metadata into another checkout or Cargo's cache.
use super::{Result, Snapshot, collect, linked, settled, workspace};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{ErrorKind, Read};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::mpsc;
use std::time::Duration;

const GRAPH: &str = "cannot resolve the selected package. Fix Cargo.toml, Cargo.lock or the offline dependency cache";
const LOCAL: &str =
    "watch requires regular inputs and local path dependencies inside this checkout";
const LIMIT: &str =
    "Cargo metadata exceeds the watch limits. Use a smaller workspace or build without --watch";
const TIMEOUT: &str = "Cargo metadata timed out. Check for another command holding the Cargo lock";
const ROOT_INPUTS: &[&str] = &[
    "Cargo.toml",
    "Cargo.lock",
    "rust-toolchain.toml",
    "rust-toolchain",
    ".cargo/config",
    ".cargo/config.toml",
];

fn metadata(quiet: bool) -> Result<Value> {
    const MAX: u64 = 32 * 1024 * 1024;
    workspace()?;
    let mut cargo = Command::new("cargo")
        .args([
            "metadata",
            "--offline",
            "--locked",
            "--format-version",
            "1",
            "--filter-platform",
            "wasm32-unknown-unknown",
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(if quiet {
            Stdio::null()
        } else {
            Stdio::inherit()
        })
        .spawn()
        .map_err(|_| GRAPH)?;
    // Bound the pipe even if metadata is unexpectedly large. Cargo can also
    // block waiting on a package-cache lock. Never let it strand the watch.
    let read = (|| {
        let stdout = cargo.stdout.take().ok_or(GRAPH)?;
        let (send, receive) = mpsc::sync_channel(1);
        std::thread::Builder::new()
            .spawn(move || {
                let mut bytes = Vec::new();
                let result = stdout.take(MAX + 1).read_to_end(&mut bytes).map(|_| bytes);
                let _ = send.send(result);
            })
            .map_err(|_| GRAPH)?;
        let bytes = receive
            .recv_timeout(Duration::from_secs(20))
            .map_err(|_| TIMEOUT)?
            .map_err(|_| GRAPH)?;
        if bytes.len() as u64 > MAX {
            return Err(LIMIT);
        }
        Ok(bytes)
    })();
    if read.is_err() {
        let _ = cargo.kill();
    }
    let status = cargo.wait().map_err(|_| GRAPH)?;
    let bytes = read?;
    if !status.success() {
        return Err(GRAPH);
    }
    serde_json::from_slice(&bytes).map_err(|_| GRAPH)
}

struct Checkout {
    root: PathBuf,
    canonical: PathBuf,
}

#[derive(Default)]
struct Inputs {
    packages: BTreeSet<PathBuf>,
    targets: BTreeSet<PathBuf>,
}

impl Checkout {
    fn relative(&self, path: &Path) -> Result<PathBuf> {
        let path = if path.is_absolute() {
            path.strip_prefix(&self.root)
                .or_else(|_| path.strip_prefix(&self.canonical))
                .map_err(|_| LOCAL)?
        } else {
            path
        };
        let mut safe = PathBuf::new();
        for part in path.components() {
            match part {
                Component::Normal(name) if !name.to_string_lossy().contains(':') => safe.push(name),
                Component::CurDir => continue,
                _ => return Err(LOCAL),
            }
        }
        if safe.as_os_str().is_empty() {
            return Err(LOCAL);
        }
        Ok(safe)
    }

    fn packages(&self, name: &str, data: &Value) -> Result<Inputs> {
        let root = Path::new(data["workspace_root"].as_str().ok_or(GRAPH)?);
        if root != self.root && root != self.canonical {
            return Err(LOCAL);
        }
        let packages = data["packages"].as_array().ok_or(GRAPH)?;
        let nodes = data["resolve"]["nodes"].as_array().ok_or(GRAPH)?;
        if packages.len() > 8192 || nodes.len() > 8192 {
            return Err(LIMIT);
        }
        let members = data["workspace_members"].as_array().ok_or(GRAPH)?;
        let mut candidates = packages
            .iter()
            .filter(|row| row["name"] == name && members.contains(&row["id"]));
        let id = candidates
            .next()
            .and_then(|row| row["id"].as_str())
            .ok_or(GRAPH)?;
        if candidates.next().is_some() {
            return Err(GRAPH);
        }
        let mut local = BTreeMap::new();
        for row in packages.iter().filter(|row| row["source"].is_null()) {
            local.insert(row["id"].as_str().ok_or(GRAPH)?, row);
        }
        let mut edges = BTreeMap::new();
        for node in nodes {
            edges.insert(
                node["id"].as_str().ok_or(GRAPH)?,
                node["deps"].as_array().ok_or(GRAPH)?,
            );
        }
        let mut todo = vec![id];
        let mut seen = BTreeSet::new();
        let mut inputs = Inputs::default();
        let mut remaining = 65536usize;
        while let Some(id) = todo.pop() {
            if !seen.insert(id) {
                continue;
            }
            if let Some(row) = local.get(id) {
                let manifest =
                    self.relative(Path::new(row["manifest_path"].as_str().ok_or(GRAPH)?))?;
                let folder = manifest
                    .parent()
                    .filter(|p| !p.as_os_str().is_empty())
                    .ok_or(LOCAL)?;
                if manifest.file_name().and_then(|p| p.to_str()) != Some("Cargo.toml") {
                    return Err(LOCAL);
                }
                check(&manifest, false)?;
                inputs.packages.insert(folder.to_owned());
                if inputs.packages.len() > 128 {
                    return Err(LIMIT);
                }
                // Cargo allows a custom lib or build-script path. Watch an
                // explicit local file without expanding its whole parent.
                for target in row["targets"].as_array().ok_or(GRAPH)? {
                    let path =
                        self.relative(Path::new(target["src_path"].as_str().ok_or(GRAPH)?))?;
                    if !path.starts_with(folder) {
                        check(&path, false)?;
                        inputs.targets.insert(path);
                        if inputs.targets.len() > 256 {
                            return Err(LIMIT);
                        }
                    }
                }
            }
            for dep in edges.get(id).ok_or(GRAPH)?.iter() {
                remaining = remaining.checked_sub(1).ok_or(LIMIT)?;
                let kinds = dep["dep_kinds"].as_array().ok_or(GRAPH)?;
                if kinds.iter().any(|kind| kind["kind"] != "dev") {
                    todo.push(dep["pkg"].as_str().ok_or(GRAPH)?);
                }
            }
        }
        if inputs.packages.is_empty() {
            return Err(GRAPH);
        }
        Ok(inputs)
    }
}

// Recheck every ancestor on each snapshot. An editor may temporarily remove
// a file during replacement, but a symlink or junction must never be followed.
fn check(path: &Path, directory: bool) -> Result<()> {
    let mut current = PathBuf::new();
    for component in path.components() {
        current.push(component);
        match fs::symlink_metadata(&current) {
            Ok(info) => {
                if linked(&info)
                    || if current == path && !directory {
                        !info.is_file()
                    } else {
                        !info.is_dir()
                    }
                {
                    return Err(LOCAL);
                }
            }
            Err(error) if error.kind() == ErrorKind::NotFound => break,
            Err(_) => return Err(LOCAL),
        }
    }
    Ok(())
}

fn snapshot(inputs: &Inputs, cases: Option<&Path>) -> Result<Snapshot> {
    let mut files = Snapshot::new();
    let mut budget = 8192;
    for path in ROOT_INPUTS
        .iter()
        .map(Path::new)
        .chain(cases)
        .chain(inputs.targets.iter().map(PathBuf::as_path))
    {
        check(path, false)?;
        collect(path, 0, &mut budget, &mut files)?;
    }
    for path in &inputs.packages {
        check(path, true)?;
        collect(path, 0, &mut budget, &mut files)?;
    }
    Ok(files)
}

fn graph_changed(old: &Snapshot, new: &Snapshot) -> bool {
    old.keys().chain(new.keys()).any(|path| {
        (path.ends_with("Cargo.toml") || ROOT_INPUTS.iter().any(|file| path == Path::new(file)))
            && old.get(path) != new.get(path)
    })
}

pub(super) fn run(
    package: &str,
    cases: Option<&str>,
    build: impl Fn() -> Result<()>,
) -> Result<()> {
    let root = std::env::current_dir().map_err(|_| LOCAL)?;
    let checkout = Checkout {
        canonical: root.canonicalize().map_err(|_| LOCAL)?,
        root,
    };
    let cases = cases.map(|p| checkout.relative(Path::new(p))).transpose()?;
    let cases = cases.as_deref();
    let mut roots = Inputs::default();
    let mut previous = snapshot(&roots, cases)?;
    let mut refresh = true;
    let mut retry = None;
    eprintln!("Watching for local changes. Press Ctrl+C to stop.");
    loop {
        if refresh {
            match metadata(retry.is_some()).and_then(|data| checkout.packages(package, &data)) {
                Ok(updated) => {
                    let before = snapshot(&roots, cases)?;
                    if graph_changed(&previous, &before) {
                        // Cargo read a moving manifest. Resolve it again after
                        // the save settles, before using any of the new paths.
                        previous = settled(
                            &previous,
                            || snapshot(&roots, cases),
                            Some(Duration::from_secs(1)),
                        )?;
                        continue;
                    }
                    roots = updated;
                    previous = snapshot(&roots, cases)?;
                    retry = None;
                }
                Err(message) => {
                    if retry.is_none() {
                        eprintln!("error: {message}. Waiting for repairs.");
                    }
                    // A broken or newly added dependency may be outside the
                    // last valid set. Retry at low frequency until it resolves.
                    retry = Some(Duration::from_secs(15));
                }
            }
        }
        if retry.is_none()
            && let Err(message) = build()
        {
            eprintln!("error: {message}");
        }
        let current = settled(&previous, || snapshot(&roots, cases), retry)?;
        refresh = retry.is_some() || graph_changed(&previous, &current);
        previous = current;
    }
}
