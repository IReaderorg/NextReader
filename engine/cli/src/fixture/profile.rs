//! Only marked workspaces resolve. Both ordinary CLI reads and profile resets
//! retain the same permanent outer lease, even as the active generation changes.
use super::{Recipe, VERSION};
use crate::{CliError, CliResult};
use nextreader_engine::data::ownership;
use serde::{Deserialize, Serialize};
use std::{
    env,
    fs::{self, File, OpenOptions},
    io::{ErrorKind, Read},
    path::{Component, Path, PathBuf},
};

const ROOT_MARKER: &str = ".nextreader-dev-home-v1";
pub(crate) const MARKER: &str = ".owner.json";
pub(crate) const LEASE: &str = ".lease";
pub(crate) const GENERATION_DIGITS: usize = 24;
const MAX_ENTRIES: usize = 16_384;

pub(crate) fn refused() -> CliError {
    CliError::new("permission").with_details(serde_json::json!({"reason":"profileOwnership"}))
}

fn valid_name(name: &str) -> bool {
    if !(1..=48).contains(&name.len())
        || !name.as_bytes()[0].is_ascii_alphanumeric()
        || !name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    {
        return false;
    }
    let lower = name.to_ascii_lowercase();
    !matches!(lower.as_str(), "con" | "aux" | "prn" | "nul")
        && !(lower.len() == 4
            && matches!(&lower[..3], "com" | "lpt")
            && lower.as_bytes()[3].is_ascii_digit())
}

pub(crate) fn name(name: &str) -> CliResult<()> {
    valid_name(name)
        .then_some(())
        .ok_or_else(|| CliError::new("invalid_input"))
}

fn location() -> CliResult<PathBuf> {
    if let Some(root) = env::var_os("NEXTREADER_DEV_HOME") {
        return Ok(PathBuf::from(root));
    }
    #[cfg(windows)]
    let cache = env::var_os("LOCALAPPDATA").map(PathBuf::from);
    #[cfg(target_os = "macos")]
    let cache = env::var_os("HOME").map(|h| PathBuf::from(h).join("Library/Caches"));
    #[cfg(not(any(windows, target_os = "macos")))]
    let cache = env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .or_else(|| env::var_os("HOME").map(|h| PathBuf::from(h).join(".cache")));
    Ok(cache.ok_or_else(refused)?.join("NextReaderDev"))
}

fn metadata(path: &Path) -> CliResult<Option<fs::Metadata>> {
    match path.symlink_metadata() {
        Ok(meta) if !ownership::link(&meta) => Ok(Some(meta)),
        Ok(_) => Err(refused()),
        Err(err) if err.kind() == ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err.into()),
    }
}

fn directory(path: &Path) -> CliResult<bool> {
    match metadata(path)? {
        None => Ok(false),
        Some(meta) if meta.is_dir() => Ok(true),
        Some(_) => Err(refused()),
    }
}

fn overlaps_library(path: &Path) -> bool {
    // The server helper resolves its configured path from the environment.
    // It does not open the library or create any directory.
    let data = nextreader_server::default_data_dir();
    #[cfg(windows)]
    let (path, data) = (
        PathBuf::from(path.to_string_lossy().to_lowercase()),
        PathBuf::from(data.to_string_lossy().to_lowercase()),
    );
    path.starts_with(&data) || data.starts_with(path)
}

/// Create exactly one private directory. The caller validates its parent
/// and decides whether a concurrent creator is allowed.
pub(crate) fn create_private(path: &Path) -> std::io::Result<()> {
    let options = fs::DirBuilder::new();
    #[cfg(unix)]
    let options = {
        use std::os::unix::fs::DirBuilderExt;
        let mut options = options;
        options.mode(0o700);
        options
    };
    options.create(path)
}

pub(crate) fn home(create: bool) -> CliResult<PathBuf> {
    let path = location()?;
    if !path.is_absolute()
        || path.parent().is_none()
        || path.to_str().is_none()
        || path
            .components()
            .any(|c| matches!(c, Component::ParentDir | Component::CurDir))
        || overlaps_library(&path)
    {
        return Err(refused());
    }
    let mut part = PathBuf::new();
    for component in path.components() {
        part.push(component);
        if matches!(component, Component::Normal(_)) && !directory(&part)? {
            if !create {
                return Ok(path);
            }
            if let Err(error) = create_private(&part)
                && (error.kind() != ErrorKind::AlreadyExists || !directory(&part)?)
            {
                return Err(error.into());
            }
        }
    }
    // A named directory is an atomic root marker even when two independent
    // workers initialize a brand-new developer home simultaneously.
    let marker = path.join(ROOT_MARKER);
    if !directory(&marker)? {
        if fs::read_dir(&path)?.next().is_some() && !directory(&marker)? {
            return Err(refused());
        }
        if create
            && let Err(error) = create_private(&marker)
            && (error.kind() != ErrorKind::AlreadyExists || !directory(&marker)?)
        {
            return Err(error.into());
        }
    }
    Ok(path)
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(crate) struct Manifest {
    pub version: u32,
    pub profile: String,
    pub generation: String,
    pub fixture: Recipe,
}

fn manifest(folder: &Path, profile: &str) -> CliResult<Manifest> {
    let path = folder.join(MARKER);
    let mut bytes = Vec::new();
    ownership::open_single(&path, OpenOptions::new().read(true))
        .map_err(|_| refused())?
        .take(4097)
        .read_to_end(&mut bytes)?;
    if bytes.len() > 4096 {
        return Err(refused());
    }
    let record: Manifest = serde_json::from_slice(&bytes).map_err(|_| refused())?;
    if record.version != VERSION
        || record.profile != profile
        || record.fixture.validate().is_err()
        || !record.generation.strip_prefix("run-").is_some_and(|id| {
            id.len() == GENERATION_DIGITS && id.bytes().all(|b| b.is_ascii_alphanumeric())
        })
    {
        return Err(refused());
    }
    Ok(record)
}

pub(crate) fn lock(folder: &Path, new: bool) -> CliResult<File> {
    let file = ownership::open_single(
        &folder.join(LEASE),
        OpenOptions::new().read(true).write(true).create_new(new),
    )
    .map_err(|_| refused())?;
    file.try_lock().map_err(|_| CliError::new("busy"))?;
    Ok(file)
}

pub(crate) struct Active {
    pub root: PathBuf,
    pub record: Manifest,
    pub lease: File,
}

pub(crate) fn active(profile: &str) -> CliResult<Active> {
    name(profile)?;
    let folder = home(false)?.join(profile);
    if !directory(&folder)? {
        return Err(CliError::new("not_found"));
    }
    let lease = lock(&folder, false)?;
    let record = manifest(&folder, profile)?;
    let root = folder.join(&record.generation);
    if !directory(&root)? || !metadata(&root.join("library.sqlite3"))?.is_some_and(|m| m.is_file())
    {
        return Err(refused());
    }
    for child in ["wasm_sources", "tmp", "logs"] {
        if !directory(&root.join(child))? {
            return Err(refused());
        }
    }
    Ok(Active {
        root,
        record,
        lease,
    })
}

pub(crate) fn resolve(profile: &str) -> CliResult<(PathBuf, File)> {
    let Active { root, lease, .. } = active(profile)?;
    check_tree(&root, |_, _| Ok(()))?;
    Ok((root, lease))
}

/// Reject links anywhere in a retained workspace, including SQLite sidecars
/// and per-source state. Post-order visits let reset delete only known paths.
pub(crate) fn check_tree(
    root: &Path,
    mut accept: impl FnMut(&Path, bool) -> CliResult<()>,
) -> CliResult<()> {
    fn visit(
        path: &Path,
        depth: u8,
        remaining: &mut usize,
        accept: &mut impl FnMut(&Path, bool) -> CliResult<()>,
    ) -> CliResult<()> {
        if depth > 12 || *remaining == 0 {
            return Err(CliError::new("limit"));
        }
        *remaining -= 1;
        let info = metadata(path)?.ok_or_else(refused)?;
        if info.is_dir() {
            for entry in fs::read_dir(path)? {
                visit(&entry?.path(), depth + 1, remaining, accept)?;
            }
        } else if !info.is_file() {
            return Err(refused());
        }
        accept(path, info.is_dir())
    }

    let mut remaining = MAX_ENTRIES;
    visit(root, 0, &mut remaining, &mut accept)
}

pub(crate) fn list() -> CliResult<Vec<String>> {
    let root = home(false)?;
    if !directory(&root)? {
        return Ok(Vec::new());
    }
    let mut names = Vec::new();
    for (index, item) in fs::read_dir(root)?.enumerate() {
        if index >= MAX_ENTRIES {
            return Err(CliError::new("limit"));
        }
        let path = item?.path();
        if let Some(profile) = path.file_name().and_then(|v| v.to_str())
            && valid_name(profile)
            && directory(&path)?
            && let Ok(record) = manifest(&path, profile)
            && directory(&path.join(record.generation))?
        {
            names.push(profile.to_owned());
        }
    }
    names.sort_unstable();
    Ok(names)
}
