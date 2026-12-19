//! Profile publication is a single manifest replacement. A failed migration,
//! validation or cancellation cannot leave the old library partially reset.
use crate::{
    CliError, CliResult, Context,
    fixture::{
        self, Recipe, VERSION,
        profile::{self, GENERATION_DIGITS, MARKER, Manifest, refused},
    },
};
use nextreader_engine::{api, data::ownership};
use serde_json::{Value, json};
use std::{
    fs,
    io::{ErrorKind, Write},
    path::Path,
};

pub(super) fn inspect(name: &str) -> CliResult<Value> {
    let current = profile::active(name)?;
    profile::check_tree(&current.root, |_, _| Ok(()))?;
    let path = current.root.join("library.sqlite3");
    let db = path.to_str().ok_or_else(refused)?;
    let report = api::library_diagnostics(db.to_owned(), true).map_err(CliError::engine)?;
    Ok(json!({
        "profile":name, "fixtureVersion":VERSION, "fixture":current.record.fixture,
        "database":report, "serverPort":0
    }))
}

pub(super) fn plan(name: Option<&str>, recipe: Recipe, keep: bool) -> Value {
    json!({"dryRun":true,"profile":name,"kept":false,"willKeep":keep,
           "fixture":recipe,"fixtureVersion":VERSION})
}

pub(super) fn create(ctx: &Context, name: Option<&str>, recipe: Recipe) -> CliResult<Value> {
    provision(ctx, name, recipe, |root| {
        fixture::populate(root, recipe, || ctx.cancelled())
    })
}

pub(super) fn provision(
    ctx: &Context,
    name: Option<&str>,
    recipe: Recipe,
    populate: impl FnOnce(&Path) -> CliResult<()>,
) -> CliResult<Value> {
    if let Some(name) = name {
        profile::name(name)?;
    }
    let root = profile::home(!ctx.dry_run)?;
    if let Some(name) = name {
        match root.join(name).symlink_metadata() {
            Ok(_) => return Err(CliError::new("conflict")),
            Err(error) if error.kind() == ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
    }
    if ctx.dry_run {
        return Ok(plan(name, recipe, true));
    }
    ctx.check()?;
    // The exclusive directory creation is the final authority if two
    // processes race on a name. Never adopt an existing empty directory.
    let folder = fixture::directory(
        Some(&root),
        name.unwrap_or("fixture-"),
        if name.is_some() { 0 } else { GENERATION_DIGITS },
    )?;
    let name = folder
        .path()
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(refused)?;
    profile::name(name)?;
    let _lease = profile::lock(folder.path(), true)?;
    let result = publish(ctx, folder.path(), name, recipe, populate)?;
    let _ = folder.keep();
    Ok(result)
}

fn publish(
    ctx: &Context,
    folder: &Path,
    name: &str,
    recipe: Recipe,
    populate: impl FnOnce(&Path) -> CliResult<()>,
) -> CliResult<Value> {
    let stage = fixture::directory(Some(folder), "run-", GENERATION_DIGITS)?;
    ctx.progress("fixtureSeed", 0, u64::from(recipe.books));
    populate(stage.path()).or_else(|error| {
        ctx.check()?;
        Err(error)
    })?;
    ctx.check()?;
    let database = fixture::verify(stage.path(), recipe)?;
    let record = Manifest {
        version: VERSION,
        profile: name.to_owned(),
        generation: stage
            .path()
            .file_name()
            .and_then(|g| g.to_str())
            .ok_or_else(refused)?
            .to_owned(),
        fixture: recipe,
    };
    let mut temp = tempfile::NamedTempFile::new_in(folder)?;
    temp.write_all(&serde_json::to_vec(&record)?)?;
    temp.as_file().sync_all()?;
    ctx.check()?;
    temp.persist(folder.join(MARKER))
        .map_err(|error| CliError::io(error.error))?;
    let _ = stage.keep();
    ctx.progress(
        "fixtureSeed",
        u64::from(recipe.books),
        u64::from(recipe.books),
    );
    Ok(json!({
        "profile":name, "fixtureVersion":VERSION, "fixture":recipe, "database":database,
        "serverPort":0, "dryRun":false, "kept":true
    }))
}

pub(super) fn reset(ctx: &Context, name: &str, recipe: Recipe) -> CliResult<Value> {
    profile::name(name)?;
    ctx.confirm()?;
    let current = profile::active(name)?;
    let folder = current.root.parent().ok_or_else(refused)?;
    // Taking an engine lease may create a file. A dry-run only inspects an
    // existing lock and never creates a lock or a staging directory.
    let engine = if ctx.dry_run {
        let path = current.root.join(".nextreader.lock");
        match ownership::open_guarded(&path, fs::OpenOptions::new().read(true).write(true)) {
            Ok(file) => {
                file.try_lock().map_err(|_| CliError::new("busy"))?;
                Some(file)
            }
            Err(error) if error.kind() == ErrorKind::NotFound => None,
            Err(error) => return Err(error.into()),
        }
    } else {
        Some(ownership::exclusive(&current.root).map_err(CliError::engine)?)
    };
    let mut retired = Vec::new();
    profile::check_tree(&current.root, |path, is_dir| {
        disposable(&current.root, path, is_dir)?;
        retired.push((path.to_owned(), is_dir));
        Ok(())
    })?;
    if ctx.dry_run {
        return Ok(plan(Some(name), recipe, true));
    }
    let mut result = publish(ctx, folder, name, recipe, |root| {
        fixture::populate(root, recipe, || ctx.cancelled())
    })?;
    // The active generation switched while BOTH leases were held. Windows
    // requires closing the old engine handle before removing its lock file.
    drop(engine);
    result["cleanupPending"] = json!(!retired.into_iter().all(|(path, is_dir)| {
        if is_dir {
            fs::remove_dir(path)
        } else {
            fs::remove_file(path)
        }
        .is_ok()
    }));
    Ok(result)
}

// Only retire files identified before publication. Unknown files, nested
// links and reparse points block reset. A late new file keeps its directory.
fn disposable(root: &Path, path: &Path, is_dir: bool) -> CliResult<()> {
    let relative = path.strip_prefix(root).map_err(|_| refused())?;
    let entries = relative
        .iter()
        .map(|p| p.to_str().ok_or_else(refused))
        .collect::<CliResult<Vec<_>>>()?;
    let recognized = if is_dir {
        matches!(
            entries.as_slice(),
            [] | ["tmp" | "logs" | "wasm_sources"] | ["wasm_sources", "state" | "wasm"]
        )
    } else {
        match entries.as_slice() {
            [
                "library.sqlite3"
                | "library.sqlite3-wal"
                | "library.sqlite3-shm"
                | "library.sqlite3-journal"
                | "library.sqlite3.downloads.lock"
                | ".nextreader.lock"
                | ".nextreader-cli.lock"
                | nextreader_engine::data::telemetry::FILE_NAME
                | "nextreader-cli.v1.json"
                | ".nextreader-server.lock"
                | ".nextreader-server.v1.json"
                | "preferences.json"
                | "vault.json",
            ]
            | ["wasm_sources", "registry.json" | "registry.json.tmp"] => true,
            ["wasm_sources", "state", file] => [
                ".cookies.json",
                ".settings.json",
                ".http_cache.json",
                ".tmp",
            ]
            .iter()
            .any(|suffix| file.ends_with(*suffix)),
            ["wasm_sources", "wasm", file] => {
                file.ends_with(".wasm") || file.ends_with(".wasm.stage")
            }
            ["tmp", file] => file.ends_with(".tmp"),
            ["logs", file] => file.ends_with(".log"),
            _ => false,
        }
    };
    recognized.then_some(()).ok_or_else(refused)
}
