use crate::domain::{
    hex_digest,
    personal_sync::{PersonalRecoveryBook, PersonalSelection},
};
use rusqlite::{Connection, params};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};

pub(super) mod bookmarks;
mod incoming;
mod outgoing;
mod recover;
pub(super) use recover::{recovery_options, recover_selected};

#[derive(Default)]
pub(super) struct RecoveryPlan {
    pub added: u32,
    pub pending: u32,
    pub duplicates: u32,
    pub unavailable: u32,
    pub titles: Vec<String>,
    pub fingerprint: String,
}

pub(super) fn recover(
    conn: &Connection,
    document: &Value,
    options: &PersonalSelection,
    apply: bool,
) -> Result<RecoveryPlan, String> {
    recover::plan(conn, document, options, apply)
}

pub(super) const BOOKS: usize = 2_000;
const CHAPTERS: usize = 10_000;
const BYTES: usize = 8 * 1024 * 1024;
const INVALID: &str = "personal.invalid";
const LIMIT: &str = "personal.limit";
const CONFLICT: &str = "personal.conflict";
const TEXT: &str = "ireader.core.source.model.Text";

fn storage(_: rusqlite::Error) -> String {
    "personal.storage".into()
}

struct Book {
    id: u32,
    source: i64,
    key: String,
    global: String,
    digest: String,
    chapter: u32,
    progress: f64,
    stamp: i64,
}

// A numeric source alone does not make an arbitrary URL safe to put on the wire.
// Keep opaque, parameterized, authenticated and private links digest-only.
fn public_key(raw: &str) -> bool {
    if raw.len() > 2048
        || raw.contains(['?', '#', '@', '%', '\\', '|', '=', ';'])
        || raw.chars().any(|c| c.is_control() || c.is_whitespace())
    {
        return false;
    }
    let Ok(url) = url::Url::parse(raw) else {
        return false;
    };
    url.scheme() == "https"
        && url
            .domain()
            .is_some_and(|host| host.contains('.') && !host.ends_with(".local"))
        && url.as_str() == raw
        && url.path_segments().is_some_and(|mut parts| {
            parts.all(|part| {
                let lower = part.to_ascii_lowercase();
                part.len() <= 120
                    && ![
                        "token",
                        "secret",
                        "signature",
                        "signed",
                        "auth",
                        "session",
                        "apikey",
                        "access_key",
                    ]
                    .iter()
                    .any(|word| lower.contains(word))
                    && part.split(['-', '_', '.']).all(|word| word.len() <= 24)
            })
        })
}

fn book_sql(conn: &Connection) -> Result<&'static str, String> {
    if crate::data::restore::table_exists(conn, "legacy_books").map_err(storage)? {
        Ok("SELECT b.id,lower(hex(b.digest)),coalesce(l.source_id,CAST(old.source_id AS TEXT)),
            coalesce(l.book_url,old.book_key), b.chapter,b.progress,CAST(round(b.last_read*1000) AS INTEGER)
            FROM books b LEFT JOIN linked_books l ON l.book_id=b.id
            LEFT JOIN legacy_books old ON old.book_id=b.id AND old.source_id<>-200")
    } else {
        Ok("SELECT b.id, lower(hex(b.digest)), l.source_id, l.book_url,
            b.chapter, b.progress, CAST(round(b.last_read*1000) AS INTEGER)
            FROM books b LEFT JOIN linked_books l ON l.book_id=b.id")
    }
}

// An imported key is an identity only. Never expose a legacy row as an active
// download link or use it after the book has been linked to another source.
fn chapter_sql(conn: &Connection) -> Result<(&'static str, &'static str), String> {
    if crate::data::restore::table_exists(conn, "legacy_chapters").map_err(storage)?
        && crate::data::restore::table_exists(conn, "legacy_books").map_err(storage)?
    {
        Ok(("coalesce(l.chapter_url,old.chapter_key)",
            "LEFT JOIN legacy_chapters old ON old.book_id=c.book_id AND old.ordinal=c.ordinal
             AND NOT EXISTS(SELECT 1 FROM linked_books live WHERE live.book_id=c.book_id)
             AND EXISTS(SELECT 1 FROM legacy_books src WHERE src.book_id=c.book_id AND src.source_id NOT IN (0,-200))"))
    } else {
        Ok(("l.chapter_url", ""))
    }
}

fn identity(row: &rusqlite::Row<'_>) -> rusqlite::Result<Book> {
    let digest: String = row.get(1)?;
    let source: Option<String> = row.get(2)?;
    let url: Option<String> = row.get(3)?;
    let (source, key) = if let (Some(raw), Some(url)) = (source, url)
        && let Ok(number) = raw.parse::<i64>()
        && number != 0
        && raw == number.to_string()
        && public_key(&url)
    {
        (number, url)
    } else {
        (0, format!("nr1-{digest}"))
    };
    Ok(Book {
        id: row.get(0)?,
        source,
        global: format!("{source}|{key}"),
        key,
        digest,
        chapter: row.get(4)?,
        progress: row.get(5)?,
        stamp: row.get(6)?,
    })
}

pub(super) fn book_key(conn: &Connection, id: u32) -> Result<String, String> {
    let book = conn
        .query_row(
            &format!("{} WHERE b.id=?1", book_sql(conn)?),
            [id],
            identity,
        )
        .map_err(storage)?;
    if book.digest.len() != 64 {
        return Err(INVALID.into());
    }
    Ok(book.global)
}

fn library(conn: &Connection) -> Result<Vec<Book>, String> {
    let mut statement = conn
        .prepare(&format!("{} ORDER BY b.id LIMIT ?1", book_sql(conn)?))
        .map_err(storage)?;
    let rows = statement
        .query_map([BOOKS as u32 + 1], identity)
        .map_err(storage)?;
    let mut books = Vec::new();
    let mut seen = HashSet::new();
    for row in rows {
        let book = row.map_err(storage)?;
        if books.len() >= BOOKS {
            return Err(LIMIT.into());
        }
        if book.digest.len() != 64 {
            return Err(INVALID.into());
        }
        if !seen.insert(book.global.clone()) {
            return Err(CONFLICT.into());
        }
        books.push(book);
    }
    Ok(books)
}

impl Book {
    fn chapter_key(&self, ordinal: u32, link: Option<&str>) -> String {
        if let Some(raw) = link {
            if self.source != 0
                && public_key(raw)
                && let (Ok(book), Ok(chapter)) = (url::Url::parse(&self.key), url::Url::parse(raw))
                && book.origin() == chapter.origin()
            {
                return raw.to_owned();
            }
            return format!(
                "nr1-{}-{}",
                self.digest,
                hex_digest(&Sha256::digest(raw.as_bytes()))
            );
        }
        format!("nr1-{}-{ordinal}", self.digest)
    }
}

struct Budget(usize);

impl std::io::Write for Budget {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        self.0 = self
            .0
            .checked_sub(data.len())
            .ok_or(std::io::ErrorKind::FileTooLarge)?;
        Ok(data.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Budget {
    fn charge(&mut self, value: &Value) -> Result<(), String> {
        serde_json::to_writer(self, value).map_err(|_| LIMIT.into())
    }
}

pub(super) fn project(conn: &Connection, options: &PersonalSelection) -> Result<Value, String> {
    outgoing::project(conn, options)
}

pub(super) fn apply(
    conn: &Connection,
    remote: &Value,
    options: &PersonalSelection,
) -> Result<u32, String> {
    Budget(BYTES).charge(remote)?;
    incoming::apply(conn, remote, options)
}

#[cfg(test)]
mod tests;
