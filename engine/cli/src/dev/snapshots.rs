//! Only freshly seeded, private libraries can be snapshot inputs. Every
//! restored profile gets an independent, verified and writable database.
mod catalog;

use super::{RecipeOptions, profiles};
use crate::{
    CliError, CliResult, Context,
    fixture::{self, Preset, Recipe, profile},
};
use catalog::Catalog;
use clap::Subcommand;
use nextreader_engine::data::{
    dev_fixture::snapshot::{self, Info},
    ownership,
};
use serde_json::{Value, json};
use std::{
    fs::OpenOptions,
    io::{self, ErrorKind, Seek},
};

#[derive(Subcommand)]
pub(crate) enum SnapshotCommand {
    /// Seed and seal a new reusable fixture. Existing snapshots are never replaced.
    Create {
        name: String,
        #[command(flatten)]
        options: RecipeOptions,
    },
    /// Read bounded snapshot headers, without copying or hashing the payloads.
    List,
    /// Check a package's metadata and full database checksum.
    Inspect { name: String },
    /// Copy the database into a new, independently writable --profile NAME.
    Restore { name: String },
    /// Remove one verified, unused snapshot. Requires --yes.
    Remove { name: String },
}

pub(super) fn run(ctx: &Context, command: SnapshotCommand) -> CliResult<Value> {
    if ctx.profile.is_some() != matches!(&command, SnapshotCommand::Restore { .. }) {
        return Err(CliError::new("invalid_input"));
    }
    match command {
        SnapshotCommand::List => {
            let mut rows = Vec::new();
            if let Some(catalog) = Catalog::acquire(false)? {
                for name in catalog.names()? {
                    ctx.check()?;
                    let mut file = catalog.open(&name)?;
                    let stored = snapshot::open(&name, &mut file).map_err(fixture::error)?;
                    rows.push(stored.info().clone());
                }
            }
            Ok(json!({"snapshots":rows, "verified":false}))
        }
        SnapshotCommand::Create { name, options } => {
            create(ctx, &name, options.resolve(Preset::Small)?)
        }
        SnapshotCommand::Inspect { name } => inspect(ctx, &name, false),
        SnapshotCommand::Remove { name } => inspect(ctx, &name, true),
        SnapshotCommand::Restore { name } => restore(ctx, &name),
    }
}

fn report(ctx: &Context, info: &Info) -> CliResult<Value> {
    let mut result = serde_json::to_value(info)?;
    result["verified"] = Value::Bool(true);
    result["dryRun"] = Value::Bool(ctx.dry_run);
    Ok(result)
}

fn create(ctx: &Context, name: &str, recipe: Recipe) -> CliResult<Value> {
    profile::name(name)?;
    if let Some(catalog) = Catalog::acquire(false)? {
        catalog.available(name)?;
    }
    if ctx.dry_run {
        return Ok(
            json!({"snapshot":name,"dryRun":true,"fixture":recipe,"fixtureVersion":fixture::VERSION,"verified":false}),
        );
    }
    let source = super::scoped(ctx, recipe)?;
    let root = source.root();
    let database = fixture::verify(root, recipe)?;
    let _exclusive = ownership::exclusive(root).map_err(CliError::engine)?;
    // Seeding closes and evicts every SQLite handle. A nonempty journal means
    // the main file is not a trusted, complete checkpoint.
    for sidecar in ["library.sqlite3-wal", "library.sqlite3-journal"] {
        match ownership::database_metadata(&root.join(sidecar)) {
            Ok(meta) if meta.len() == 0 => {}
            Ok(_) => return Err(CliError::new("busy")),
            Err(error) if error.kind() == ErrorKind::NotFound => {}
            Err(error) => return Err(error.into()),
        }
    }
    let mut input =
        ownership::open_single(&root.join("library.sqlite3"), OpenOptions::new().read(true))?;
    ctx.check()?;
    let catalog = Catalog::acquire(true)?.ok_or_else(profile::refused)?;
    let info = catalog.publish(name, |out| {
        let info = snapshot::seal(name, recipe, &mut input, out, || ctx.cancelled())
            .map_err(fixture::error)?;
        out.rewind()?;
        snapshot::open(name, out)
            .map_err(fixture::error)?
            .copy_to(&mut io::sink(), || ctx.cancelled())
            .map_err(fixture::error)?;
        ctx.check()?;
        Ok(info)
    })?;
    let mut result = report(ctx, &info)?;
    result["database"] = serde_json::to_value(database)?;
    Ok(result)
}

fn inspect(ctx: &Context, name: &str, remove: bool) -> CliResult<Value> {
    profile::name(name)?;
    if remove {
        ctx.confirm()?;
    }
    let catalog = Catalog::existing()?;
    let mut file = catalog.open(name)?;
    let stored = snapshot::open(name, &mut file).map_err(fixture::error)?;
    let mut result = report(ctx, stored.info())?;
    stored
        .copy_to(&mut io::sink(), || ctx.cancelled())
        .map_err(fixture::error)?;
    ctx.check()?;
    if remove {
        if !ctx.dry_run {
            catalog.remove(name, &file)?;
        }
        result["removed"] = Value::Bool(!ctx.dry_run);
    }
    Ok(result)
}

fn restore(ctx: &Context, name: &str) -> CliResult<Value> {
    profile::name(name)?;
    let destination = ctx
        .profile
        .as_deref()
        .ok_or_else(|| CliError::new("invalid_input"))?;
    profile::name(destination)?;
    // Retain the package handle throughout publication, but release the
    // catalog lease before hashing so unrelated restores can overlap.
    let mut file = Catalog::existing()?.open(name)?;
    let stored = snapshot::open(name, &mut file).map_err(fixture::error)?;
    let recipe = stored.info().fixture;
    let mut result = if ctx.dry_run {
        stored
            .copy_to(&mut io::sink(), || ctx.cancelled())
            .map_err(fixture::error)?;
        profiles::create(ctx, Some(destination), recipe)?
    } else {
        profiles::provision(ctx, Some(destination), recipe, |stage| {
            let mut output = ownership::open_single(
                &stage.join("library.sqlite3"),
                OpenOptions::new().write(true).create_new(true),
            )?;
            stored
                .copy_to(&mut output, || ctx.cancelled())
                .map_err(fixture::error)?;
            output.sync_all()?;
            fixture::workspace(stage)
        })?
    };
    result["snapshot"] = Value::String(name.to_owned());
    result["verified"] = Value::Bool(true);
    Ok(result)
}
