//! Fingerprint only domains a restore can merge. Missing tables and empty
//! tables have the same logical contents on a new profile. No vault values,
//! provider credentials, file names or application settings are returned.
use super::{db_error, table_exists};
use rusqlite::{Connection, Row, params, types::ValueRef};
use sha2::{Digest, Sha256};

const LIMIT: &str = "restore.limit";
const MAX_ROWS: usize = 1_000_000;
const MAX_BYTES: usize = 256 * 1024 * 1024;
const MAX_BODY: usize = 32 * 1024 * 1024;

pub(in crate::data) struct Guard {
    hash: Sha256,
    rows: usize,
    bytes: usize,
}

impl Guard {
    pub(in crate::data) fn new(db: &str, archive: &[u8; 32]) -> Result<Self, String> {
        let mut guard = Self {
            hash: Sha256::new()
                .chain_update(b"omnira/restore/preview/v1\0")
                .chain_update(archive),
            rows: MAX_ROWS,
            bytes: MAX_BYTES,
        };
        let path = std::path::absolute(db).map_err(|_| "restore.invalid")?;
        guard.field(1, path.as_os_str().as_encoded_bytes())?;
        Ok(guard)
    }

    pub(in crate::data) fn finish(self) -> String {
        crate::domain::hex_digest(&self.hash.finalize())
    }

    pub(in crate::data) fn catalog(&mut self, conn: &Connection) -> Result<(), String> {
        self.scan(
            conn,
            "books",
            "SELECT id,digest,chapter_count FROM books ORDER BY id",
        )?;
        self.scan(
            conn,
            "legacy_books",
            "SELECT source_id,book_key,book_id FROM legacy_books ORDER BY source_id,book_key",
        )?;
        self.scan(
            conn,
            "categories",
            "SELECT id,name FROM categories ORDER BY id",
        )
    }

    /// Only the decision to keep a matching local owner affects this archive.
    /// Do not bind unrelated playback, page movement, titles, or private URLs.
    pub(in crate::data) fn media_conflict(
        &mut self,
        key: &[u8; 32],
        saved: bool,
    ) -> Result<(), String> {
        self.field(if saved { 10 } else { 11 }, key)
    }

    /// Only fixed, indexed queries supplied by the owning merge code. Each
    /// value is framed with its storage class and byte length. Ordering and
    /// table boundaries make inserts and deletions observable too.
    pub(in crate::data) fn scan(
        &mut self,
        conn: &Connection,
        table: &str,
        sql: &str,
    ) -> Result<(), String> {
        self.field(2, table.as_bytes())?;
        if table_exists(conn, table).map_err(db_error)? {
            let mut query = conn.prepare(sql).map_err(db_error)?;
            let mut rows = query.query([]).map_err(db_error)?;
            while let Some(row) = rows.next().map_err(db_error)? {
                self.row(row)?;
            }
        }
        Ok(())
    }

    /// Translations can attach only to a matching source text. Check that
    /// individual body without fetching the rest of the user's collection.
    pub(in crate::data) fn chapter(
        &mut self,
        conn: &Connection,
        id: u32,
        ordinal: u32,
    ) -> Result<(), String> {
        self.field(3, &id.to_le_bytes())?;
        self.field(4, &ordinal.to_le_bytes())?;
        let mut query = conn
            .prepare_cached(
                "SELECT available, CASE WHEN available=0 THEN ''
                    WHEN octet_length(body)<=?3 THEN body END
             FROM chapters WHERE book_id=?1 AND ordinal=?2",
            )
            .map_err(db_error)?;
        let mut rows = query
            .query(params![id, ordinal, self.bytes.min(MAX_BODY) as i64])
            .map_err(db_error)?;
        if let Some(row) = rows.next().map_err(db_error)? {
            if matches!(row.get_ref(1).map_err(db_error)?, ValueRef::Null) {
                return Err(LIMIT.into());
            }
            self.row(row)?;
        }
        Ok(())
    }

    fn row(&mut self, row: &Row<'_>) -> Result<(), String> {
        self.rows = self.rows.checked_sub(1).ok_or(LIMIT)?;
        self.hash.update([5]);
        for index in 0..row.as_ref().column_count() {
            match row.get_ref(index).map_err(db_error)? {
                ValueRef::Null => self.field(6, &[])?,
                ValueRef::Integer(n) => self.field(7, &n.to_le_bytes())?,
                ValueRef::Real(n) => self.field(8, &n.to_bits().to_le_bytes())?,
                ValueRef::Text(s) => self.field(9, s)?,
                ValueRef::Blob(b) => self.field(10, b)?,
            }
        }
        Ok(())
    }

    fn field(&mut self, kind: u8, bytes: &[u8]) -> Result<(), String> {
        self.bytes = self.bytes.checked_sub(bytes.len()).ok_or(LIMIT)?;
        self.hash.update([kind]);
        self.hash.update((bytes.len() as u64).to_le_bytes());
        self.hash.update(bytes);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bounded_and_framed_including_empty_and_typed_values() {
        let db = Connection::open_in_memory().expect("memory");
        db.execute_batch("CREATE TABLE sample(a,b); INSERT INTO sample VALUES('ab','c');")
            .expect("seed sample");
        let fingerprint = || {
            let mut guard = Guard::new("synthetic", &[3; 32]).expect("build guard");
            guard
                .scan(&db, "sample", "SELECT a,b FROM sample ORDER BY rowid")
                .expect("scan sample");
            guard.finish()
        };
        let before = fingerprint();
        db.execute_batch("UPDATE sample SET a='a',b='bc'")
            .expect("change field boundaries");
        assert_ne!(before, fingerprint());
        let before = fingerprint();
        db.execute_batch("UPDATE sample SET a=x'61'")
            .expect("change storage type");
        assert_ne!(before, fingerprint());
        let mut guard = Guard::new("synthetic", &[3; 32]).expect("build guard");
        guard.rows = 0;
        assert_eq!(
            guard
                .scan(&db, "sample", "SELECT * FROM sample")
                .expect_err("row limit"),
            LIMIT
        );
        guard.rows = 1;
        guard.bytes = "sample".len();
        assert_eq!(
            guard
                .scan(&db, "sample", "SELECT * FROM sample")
                .expect_err("byte limit"),
            LIMIT
        );
    }
}
