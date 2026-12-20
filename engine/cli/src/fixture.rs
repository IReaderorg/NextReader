//! Single owner for private, disposable benchmark and development libraries.
pub(crate) mod legacy;
pub(crate) mod profile;
pub(crate) use nextreader_engine::data::dev_fixture::{Preset, Recipe, VERSION};
pub(crate) use profile::resolve;

use crate::{CliError, CliResult};
use nextreader_engine::{
    api,
    data::dev_fixture::{self, Error},
    domain::diagnostics::{LibraryDiagnostics, LibraryHealth},
};
use std::{fs, path::Path};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct FixtureSpec {
    pub books: u32,
    pub chapters: u32,
}

impl FixtureSpec {
    pub(crate) fn resolve(books: Option<u32>, chapters: Option<u32>) -> CliResult<Self> {
        let books = books.unwrap_or_else(|| chapters.unwrap_or(100).min(100));
        let chapters = chapters.unwrap_or_else(|| books.saturating_mul(10));
        Recipe::custom(books, chapters, 0, 0).map_err(error)?;
        Ok(Self { books, chapters })
    }
}

pub(crate) fn error(error: Error) -> CliError {
    CliError::new(match error {
        Error::Invalid => "invalid_input",
        Error::Occupied => "conflict",
        Error::Damaged => "damaged",
        Error::Incompatible => "incompatible",
        Error::Limit => "limit",
        Error::Interrupted => "interrupted",
        Error::Storage => "storage",
        Error::Contract => "contract",
    })
}

/// Create private staging directories without an intermediate world-readable
/// state. Zero random bytes reserves an exact, previously validated name.
pub(crate) fn directory(
    parent: Option<&Path>,
    prefix: &str,
    random: usize,
) -> CliResult<tempfile::TempDir> {
    let mut builder = tempfile::Builder::new();
    builder.prefix(prefix).rand_bytes(random);
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        builder.permissions(fs::Permissions::from_mode(0o700));
    }
    let created = match parent {
        Some(parent) => builder.tempdir_in(parent),
        None => builder.tempdir(),
    };
    created.map_err(|error| match error.kind() {
        std::io::ErrorKind::AlreadyExists => CliError::new("conflict"),
        _ => error.into(),
    })
}

pub(crate) fn populate(
    root: &Path,
    recipe: Recipe,
    cancelled: impl FnMut() -> bool,
) -> CliResult<()> {
    dev_fixture::seed(root, recipe, cancelled).map_err(error)?;
    workspace(root)
}

pub(crate) fn workspace(root: &Path) -> CliResult<()> {
    for directory in ["wasm_sources", "tmp", "logs"] {
        fs::create_dir(root.join(directory))?;
    }
    Ok(())
}

pub(crate) fn verify(root: &Path, recipe: Recipe) -> CliResult<LibraryDiagnostics> {
    let path = root.join("library.sqlite3");
    let db = path
        .to_str()
        .ok_or_else(|| CliError::new("invalid_input"))?;
    let result = api::library_diagnostics(db.to_owned(), true).map_err(CliError::engine)?;
    let matches = match recipe.preset {
        Preset::Corrupted => result.status == LibraryHealth::Damaged,
        Preset::Migration => {
            result.status == LibraryHealth::NeedsUpgrade && result.schema_version == 5
        }
        _ => {
            result.status == LibraryHealth::Healthy
                && result.counts.as_ref().is_some_and(|counts| {
                    counts.books == i64::from(recipe.books)
                        && counts.chapters == i64::from(recipe.chapters)
                        && counts.categories == i64::from(recipe.categories)
                })
        }
    };
    if !matches {
        let code = match result.status {
            LibraryHealth::Busy => "busy",
            LibraryHealth::TimedOut => "timeout",
            LibraryHealth::Unavailable => "storage",
            _ => "contract",
        };
        return Err(CliError::new(code));
    }
    Ok(result)
}

pub(crate) struct Fixture {
    root: tempfile::TempDir,
    db: String,
    spec: FixtureSpec,
}

impl Fixture {
    /// Benchmark recipe. Preserve the baseline's IDs, chapter distribution,
    /// dates and titles. Never warm up a measured query during setup.
    pub(crate) fn create(spec: FixtureSpec, cancelled: impl FnMut() -> bool) -> CliResult<Self> {
        let recipe = Recipe::custom(spec.books, spec.chapters, 0, 0).map_err(error)?;
        Self::from_recipe(recipe, cancelled)
    }

    pub(crate) fn from_recipe(recipe: Recipe, cancelled: impl FnMut() -> bool) -> CliResult<Self> {
        let root = directory(None, "nextreader-dev-", profile::GENERATION_DIGITS)?;
        let db = root.path().join("library.sqlite3");
        let db = db
            .to_str()
            .ok_or_else(|| CliError::new("invalid_input"))?
            .to_owned();
        populate(root.path(), recipe, cancelled)?;
        Ok(Self {
            root,
            db,
            spec: FixtureSpec {
                books: recipe.books,
                chapters: recipe.chapters,
            },
        })
    }

    pub(crate) fn db(&self) -> String {
        self.db.clone()
    }

    pub(crate) fn root(&self) -> &Path {
        self.root.path()
    }

    pub(crate) fn source_dir(&self) -> String {
        self.root()
            .join("wasm_sources")
            .to_string_lossy()
            .into_owned()
    }

    pub(crate) fn spec(&self) -> FixtureSpec {
        self.spec
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        api::release_idle_library(self.db());
    }
}
