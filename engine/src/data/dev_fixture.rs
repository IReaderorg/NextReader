//! Synthetic libraries for the CLI and its benchmarks only. Build inside a new,
//! empty staging directory. The caller publishes it only after verification.
mod books;
mod historical;
pub mod snapshot;
mod states;
#[cfg(test)]
mod tests;

pub use historical::{HISTORICAL_VERSIONS, verify_migrations};

use super::{
    ownership,
    sqlite::{self, SqliteLibrary},
};
use crate::domain::linked::MAX_CHAPTERS;
use rusqlite::TransactionBehavior;
use serde::{Deserialize, Serialize};
use std::{fs, io::Write, path::Path};

/// Increment when generated content or row selection changes.
pub const VERSION: u32 = 1;
const DAMAGED_BYTES: &[u8] = b"Omnira synthetic recovery fixture\n";
const MAX_BOOKS: u32 = 10_000;
const MAX_BOOK_CHAPTERS: u32 = 10_000;
const MAX_TOTAL_CHAPTERS: u32 = 100_000;
const MAX_CATEGORIES: u32 = 10_000;
const EPOCH: i64 = 1_700_000_000;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Preset {
    Empty,
    Small,
    Large,
    Rtl,
    Offline,
    Migration,
    Corrupted,
    Downloads,
    Conflicts,
    Accessibility,
    Reader,
    Translation,
    Speech,
    Custom,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Recipe {
    pub preset: Preset,
    pub books: u32,
    pub chapters: u32,
    pub categories: u32,
    pub seed: u32,
}

impl Recipe {
    pub fn preset(preset: Preset, seed: u32) -> Self {
        let (books, chapters, categories) = match preset {
            Preset::Empty | Preset::Corrupted => (0, 0, 0),
            Preset::Migration => (1, 1, 0),
            Preset::Small => (12, 120, 3),
            Preset::Large => (MAX_BOOKS, MAX_TOTAL_CHAPTERS, 0),
            Preset::Rtl | Preset::Accessibility => (4, 16, 2),
            Preset::Offline => (6, 36, 2),
            Preset::Downloads => (12, 60, 0),
            Preset::Conflicts | Preset::Translation => (3, 12, 0),
            Preset::Reader | Preset::Speech => (3, 9, 0),
            Preset::Custom => (100, 1_000, 0),
        };
        Self {
            preset,
            books,
            chapters,
            categories,
            seed,
        }
    }

    pub fn custom(books: u32, chapters: u32, categories: u32, seed: u32) -> Result<Self, Error> {
        let recipe = Self {
            preset: Preset::Custom,
            books,
            chapters,
            categories,
            seed,
        };
        recipe.validate()?;
        Ok(recipe)
    }

    pub fn validate(self) -> Result<(), Error> {
        let valid = if self.preset == Preset::Custom {
            (1..=MAX_BOOKS).contains(&self.books)
                && (self.books..=MAX_TOTAL_CHAPTERS).contains(&self.chapters)
                && self.chapters.div_ceil(self.books) <= MAX_BOOK_CHAPTERS.min(MAX_CHAPTERS as u32)
                && self.categories <= MAX_CATEGORIES
        } else {
            self == Self::preset(self.preset, self.seed)
        };
        valid.then_some(()).ok_or(Error::Invalid)
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum Error {
    Invalid,
    Occupied,
    Damaged,
    Incompatible,
    Limit,
    Interrupted,
    Storage,
    Contract,
}

impl From<rusqlite::Error> for Error {
    fn from(_: rusqlite::Error) -> Self {
        Self::Storage
    }
}

fn checkpoint(cancelled: &mut impl FnMut() -> bool) -> Result<(), Error> {
    if cancelled() {
        Err(Error::Interrupted)
    } else {
        Ok(())
    }
}

fn destination(root: &Path) -> Result<String, Error> {
    if !root.is_absolute()
        || !fs::symlink_metadata(root)
            .is_ok_and(|metadata| metadata.is_dir() && !ownership::link(&metadata))
        || fs::read_dir(root)
            .map_err(|_| Error::Storage)?
            .next()
            .is_some()
    {
        return Err(Error::Occupied);
    }
    let path = root.join("library.sqlite3");
    path.to_str().map(str::to_owned).ok_or(Error::Invalid)
}

fn damaged(db: &str) -> Result<(), Error> {
    ownership::open_single(
        Path::new(db),
        fs::OpenOptions::new().create_new(true).write(true),
    )
    .map_err(|e| match e.kind() {
        std::io::ErrorKind::AlreadyExists => Error::Occupied,
        _ => Error::Storage,
    })?
    .write_all(DAMAGED_BYTES)
    .map_err(|_| Error::Storage)
}

/// The directory must be a new private workspace. Never take a caller-supplied
/// database path. Even the malformed preset is written to a fresh file only.
pub fn seed(root: &Path, recipe: Recipe, mut cancelled: impl FnMut() -> bool) -> Result<(), Error> {
    recipe.validate()?;
    checkpoint(&mut cancelled)?;
    let db = destination(root)?;
    let result = match recipe.preset {
        Preset::Corrupted => damaged(&db),
        Preset::Migration => historical::stage(&db, 5, recipe.seed),
        _ => populate(&db, recipe, &mut cancelled),
    };
    // Benchmarks start with cold handles. On Windows this also lets the caller
    // remove a cancelled staging directory immediately.
    sqlite::evict_path(&db);
    result?;
    checkpoint(&mut cancelled)
}

fn populate(db: &str, recipe: Recipe, cancelled: &mut impl FnMut() -> bool) -> Result<(), Error> {
    if !sqlite::create_fixture(db).map_err(|_| Error::Storage)? {
        return Err(Error::Occupied);
    }
    {
        let mut library = SqliteLibrary::open(db).map_err(|_| Error::Storage)?;
        let tx = library
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        books::insert(&tx, recipe, cancelled)?;
        states::prepare(&tx, recipe)?;
        checkpoint(cancelled)?;
        tx.commit()?;
    }
    if matches!(recipe.preset, Preset::Offline | Preset::Conflicts) {
        states::sync_checkpoint(db, recipe.preset)?;
    }
    Ok(())
}
