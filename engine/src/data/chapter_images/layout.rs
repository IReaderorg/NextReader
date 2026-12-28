//! Device-local presentation only. A reset retains the version so that an
//! editor opened before a save/reset cycle cannot overwrite a later choice.
use crate::{
    data::{collection_page::read, sqlite::SqliteLibrary},
    domain::{
        hex_digest,
        illustrated::{ImageBookLayout, ImageBookLayoutState},
        valid_position_revision,
    },
};
use rusqlite::{Connection, TransactionBehavior, params};
use sha2::{Digest, Sha256};

pub(in crate::data) const SCHEMA: &str = "
    CREATE TABLE IF NOT EXISTS image_book_layout (
        book_id INTEGER PRIMARY KEY REFERENCES books(id) ON DELETE CASCADE,
        version INTEGER NOT NULL CHECK(typeof(version)='integer' AND version BETWEEN 1 AND 4294967295),
        layout TEXT CHECK(layout IS NULL OR (typeof(layout)='text' AND octet_length(layout) BETWEEN 1 AND 128))
    );";

const INVALID: &str = "imageLayout.invalid";
const STALE: &str = "imageLayout.stale";
const UNAVAILABLE: &str = "imageLayout.unavailable";

fn valid(layout: &ImageBookLayout) -> bool {
    matches!(layout.mode.as_str(), "ltr" | "rtl" | "webtoon")
        && matches!(layout.fit.as_str(), "contain" | "width" | "height")
}

/// Called inside the file import transaction only for a newly inserted
/// illustrated book. The ordinary reset action returns to device defaults.
pub(in crate::data) fn initial_rtl_layout(conn: &Connection, id: i64) -> Result<(), String> {
    let layout = ImageBookLayout {
        mode: "rtl".into(),
        fit: "contain".into(),
        paired: false,
        cover: true,
        wide: false,
    };
    let stored = serde_json::to_string(&layout).map_err(|_| INVALID)?;
    conn.execute(
        "INSERT INTO image_book_layout(book_id,version,layout) VALUES(?1,1,?2)",
        params![id, stored],
    )
    .map_err(|_| crate::data::collection_page::STORAGE)?;
    Ok(())
}

fn current(conn: &Connection, db: &str, id: u32) -> Result<(u32, ImageBookLayoutState), String> {
    // A linked title can be read a page at a time before an offline image set
    // exists. Bind its display choice to the same book and link revision. This
    // never changes availability, access to the source or download rights.
    let (version, stored, mut digest) = conn
        .query_row(
            "SELECT b.digest,b.link_revision,coalesce(l.version,0),l.layout
             FROM books b LEFT JOIN image_book_layout l ON l.book_id=b.id
             WHERE b.id=?1 AND octet_length(b.digest)=32
               AND (l.layout IS NULL OR octet_length(l.layout) BETWEEN 1 AND 128)
               AND (EXISTS (
                 SELECT 1 FROM linked_books lnk
                 WHERE lnk.book_id=b.id AND EXISTS (
                   SELECT 1 FROM linked_chapters c WHERE c.book_id=lnk.book_id)
               ) OR EXISTS (
                 SELECT 1 FROM chapter_image_sets s
                 WHERE s.book_id=b.id
                   AND EXISTS (SELECT 1 FROM chapters c
                       WHERE c.book_id=s.book_id AND c.ordinal=s.ordinal AND c.available=1)
                   AND EXISTS (SELECT 1 FROM chapter_images i
                       WHERE i.book_id=s.book_id AND i.ordinal=s.ordinal)
               ))",
            [id],
            |row| {
                let identity = row.get_ref(0)?.as_blob()?;
                let link: u32 = row.get(1)?;
                let version: u32 = row.get(2)?;
                let stored: Option<String> = row.get(3)?;
                let digest = Sha256::new()
                    .chain_update(b"nextreader/image-layout/v1\0")
                    .chain_update(id.to_be_bytes())
                    .chain_update(identity)
                    .chain_update(link.to_be_bytes())
                    .chain_update(version.to_be_bytes());
                Ok((version, stored, digest))
            },
        )
        .map_err(|_| UNAVAILABLE)?;
    let layout = stored
        .as_deref()
        .map(serde_json::from_str::<ImageBookLayout>)
        .transpose()
        .map_err(|_| UNAVAILABLE)?;
    if layout.as_ref().is_some_and(|value| !valid(value)) {
        return Err(UNAVAILABLE.into());
    }
    let path = std::path::absolute(db).map_err(|_| UNAVAILABLE)?;
    let bytes = stored.as_deref().unwrap_or_default().as_bytes();
    digest.update((bytes.len() as u32).to_be_bytes());
    digest.update(bytes);
    digest.update(path.as_os_str().as_encoded_bytes());
    let revision = hex_digest(&digest.finalize());
    Ok((version, ImageBookLayoutState { revision, layout }))
}

pub(crate) fn book_layout(db: &str, id: u32) -> Result<ImageBookLayoutState, String> {
    if db.is_empty() || id == 0 {
        return Err(INVALID.into());
    }
    read(db, |conn| current(conn, db, id).map(|(_, state)| state)).map_err(|_| UNAVAILABLE.into())
}

pub(crate) fn save_book_layout(
    db: &str,
    id: u32,
    revision: &str,
    layout: Option<ImageBookLayout>,
) -> Result<ImageBookLayoutState, String> {
    if db.is_empty()
        || id == 0
        || !valid_position_revision(revision)
        || layout.as_ref().is_some_and(|value| !valid(value))
    {
        return Err(INVALID.into());
    }
    let mut library = SqliteLibrary::open_existing(db).map_err(|_| UNAVAILABLE)?;
    let tx = library
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| UNAVAILABLE)?;
    let (version, mut state) = current(&tx, db, id)?;
    if state.revision != revision {
        return Err(STALE.into());
    }
    if layout != state.layout {
        let version = version.checked_add(1).ok_or(UNAVAILABLE)?;
        let stored = layout
            .as_ref()
            .map(serde_json::to_string)
            .transpose()
            .map_err(|_| INVALID)?;
        tx.execute(
            "INSERT INTO image_book_layout(book_id,version,layout) VALUES(?1,?2,?3)
             ON CONFLICT(book_id) DO UPDATE SET version=excluded.version,layout=excluded.layout",
            params![id, version, stored],
        )
        .map_err(|_| UNAVAILABLE)?;
        let (saved, updated) = current(&tx, db, id)?;
        if saved != version || updated.layout != layout {
            return Err(UNAVAILABLE.into());
        }
        state = updated;
    }
    tx.commit().map_err(|_| UNAVAILABLE)?;
    Ok(state)
}
