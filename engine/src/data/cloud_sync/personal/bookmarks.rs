//! An agreed bookmark can later be cleared on either device. An IReader
//! fetch date is not a bookmark timestamp. Hold that one difference while
//! syncing other fields, and apply removals only after a separate review.
use super::*;
use crate::domain::{
    hex_digest,
    personal_sync::{PersonalBookmarkDifference, PersonalBookmarkReview},
};
use manifest::bookmarks::{Comparison, differences};
use rusqlite::OptionalExtension;
use std::collections::{BTreeMap, BTreeSet, HashMap};

const PAGE: usize = 100;
const MAX_MARKS: usize = 10_000;
type Key = [u8; 32];

fn key(row: &Value) -> Result<Key, String> {
    let mut digest = Sha256::new().chain_update(b"nextreader/bookmark/v1");
    for name in ["bookGlobalId", "globalId", "key"] {
        let field = row[name]
            .as_str()
            .filter(|v| !v.is_empty() && v.len() <= 4096)
            .ok_or(INVALID)?;
        digest.update((field.len() as u32).to_be_bytes());
        digest.update(field.as_bytes());
    }
    Ok(digest.finalize().into())
}

pub(super) struct Baseline {
    scope: Key,
    marks: BTreeSet<Key>,
    unknown: bool,
}

impl Baseline {
    fn scope(local: &Local, client: &providers::Client) -> Result<Key, String> {
        Ok(account_token(
            local,
            client,
            Sha256::new().chain_update(b"nextreader/bookmark-account/v1"),
        )?
        .finalize()
        .into())
    }

    pub(super) fn load(
        conn: &Connection,
        local: &Local,
        client: &providers::Client,
    ) -> Result<Self, String> {
        let scope = Self::scope(local, client)?;
        let data = conn
            .query_row(
                "SELECT marks FROM personal_bookmark_base WHERE singleton=1 AND scope=?1",
                [scope.as_slice()],
                |row| row.get::<_, Vec<u8>>(0),
            )
            .optional()
            .map_err(|_| STORAGE)?;
        // An older device database may have synced before marks were tracked.
        // On that first upgrade, preserve both sides of any disagreement.
        let unknown = data.is_none() && local.status.last_synced_ms > 0;
        let bytes = data.unwrap_or_default();
        let (keys, remainder) = bytes.as_chunks::<32>();
        if keys.len() > MAX_MARKS || !remainder.is_empty() {
            return Err(STORAGE.into());
        }
        let marks = keys.iter().copied().collect();
        Ok(Self {
            scope,
            marks,
            unknown,
        })
    }

    fn store(&self, conn: &Connection, conflicts: usize) -> Result<(), String> {
        if self.marks.len() > MAX_MARKS || conflicts > MAX_MARKS {
            return Err(LIMIT.into());
        }
        let mut bytes = Vec::with_capacity(self.marks.len() * 32);
        for id in &self.marks {
            bytes.extend_from_slice(id);
        }
        conn.execute(
            "INSERT INTO personal_bookmark_base(singleton,scope,marks,conflicts)
             VALUES(1,?1,?2,?3) ON CONFLICT(singleton) DO UPDATE SET
             scope=excluded.scope,marks=excluded.marks,conflicts=excluded.conflicts",
            params![self.scope.as_slice(), bytes, conflicts as u32],
        )
        .map_err(|_| STORAGE)?;
        Ok(())
    }

    /// The ordinary union has already appended new keys. For held entries
    /// retain the provider's value on upload and suppress just that incoming
    /// flag after the conditional write, without suppressing read flags.
    pub(super) fn plan(
        mut self,
        local: &Value,
        remote: &Value,
        combined: &mut Value,
    ) -> Result<Plan, String> {
        let mut incoming = Vec::new();
        let mut conflicts = 0;
        let mut next = BTreeSet::new();
        let mut by_id = HashMap::new();
        for row in local["chapters"].as_array().ok_or(INVALID)? {
            let id = row["globalId"].as_str().ok_or(INVALID)?;
            if by_id.insert(id, row).is_some() {
                return Err(CONFLICT.into());
            }
        }
        let removed = merge::tombstones(remote)?;
        let old = remote["chapters"].as_array();
        for (index, row) in combined
            .get_mut("chapters")
            .and_then(Value::as_array_mut)
            .into_iter()
            .flatten()
            .enumerate()
        {
            let id = row["globalId"].as_str().ok_or(INVALID)?;
            let Some(&mine) = by_id.get(id) else { continue };
            if removed.chapters.contains(id)
                || removed
                    .books
                    .contains(mine["bookGlobalId"].as_str().ok_or(INVALID)?)
            {
                continue;
            }
            if row["bookGlobalId"] != mine["bookGlobalId"] || row["key"] != mine["key"] {
                return Err(CONFLICT.into());
            }
            if row["bookmark"] != true {
                continue;
            }
            let identity = key(mine)?;
            next.insert(identity);
            if !(self.unknown || self.marks.contains(&identity)) {
                continue;
            }
            let Some(previous) = old.and_then(|rows| rows.get(index)) else {
                continue;
            };
            if previous["globalId"] != row["globalId"] {
                return Err(CONFLICT.into());
            }
            let Some(saved) = previous["bookmark"].as_bool() else {
                continue;
            };
            if saved != mine["bookmark"].as_bool().ok_or(INVALID)? {
                conflicts += 1;
                row["bookmark"] = Value::Bool(saved);
                if saved {
                    incoming.push(index);
                }
            }
        }
        self.marks = next;
        Ok(Plan {
            base: self,
            incoming,
            conflicts,
        })
    }
}

pub(super) struct Plan {
    base: Baseline,
    incoming: Vec<usize>,
    conflicts: usize,
}

impl Plan {
    pub(super) fn prepare_local(self, conn: &Connection, remote: &mut Value) -> Result<(), String> {
        for index in self.incoming {
            remote["chapters"][index]["bookmark"] = Value::Bool(false);
        }
        self.base.store(conn, self.conflicts)
    }
}

struct Review {
    lease: Lease,
    local: Local,
    client: providers::Client,
    existing: transport::Existing,
    comparison: Comparison,
    token: String,
}

impl Review {
    fn fetch(db: &str, revision: i64, approved_url: &str) -> Result<Self, String> {
        let lease = Lease::enter(db)?;
        let local = transaction(db, Deferred, |conn| read(conn, Some(revision)))?;
        if local.status.url != approved_url || !local.status.selection.chapters {
            return Err(CHANGED.into());
        }
        if !local.status.connected {
            return Err(ACCOUNT.into());
        }
        let mut client = providers::Client::open(db, &local, &lease)?;
        transaction(db, Deferred, |conn| {
            guard(conn, &local, client.session(), &lease)
        })?;
        // Never patch the legacy read-only recovery tables or create a missing manifest.
        let existing = client.fetch()?;
        let comparison = transaction(db, Deferred, |conn| {
            guard(conn, &local, client.session(), &lease)?;
            differences(conn, &existing.document)
        })?;
        let mut hash = selection_token(&local, &client)?
            .chain_update(b"nextreader/bookmark-decisions/v1")
            .chain_update(revision.to_be_bytes())
            .chain_update(Sha256::digest(approved_url.as_bytes()))
            .chain_update(existing.version.unwrap_or(-1).to_be_bytes())
            .chain_update(Sha256::digest(
                serde_json::to_vec(&existing.document).map_err(|_| INVALID)?,
            ));
        // Reuse a single label buffer even for a book with thousands of marks.
        let mut row_bytes = Vec::new();
        for row in &comparison.rows {
            row_bytes.clear();
            serde_json::to_writer(&mut row_bytes, row).map_err(|_| INVALID)?;
            hash.update(&row_bytes);
        }
        lease.check()?;
        Ok(Self {
            lease,
            local,
            client,
            existing,
            comparison,
            token: hex_digest(&hash.finalize()),
        })
    }

    fn current(&self, conn: &Connection) -> Result<(), String> {
        guard(conn, &self.local, self.client.session(), &self.lease)?;
        if differences(conn, &self.existing.document)? != self.comparison {
            return Err(CHANGED.into());
        }
        self.lease.check()
    }

    fn baseline(&self, decisions: &BTreeMap<usize, bool>) -> Result<Baseline, String> {
        let chapters = &self.existing.document["chapters"];
        let mut marks = BTreeSet::new();
        for &index in &self.comparison.agreed {
            marks.insert(key(&chapters[index])?);
        }
        // Unselected differences are held too, so automatic sync on this
        // device does not silently settle them after the first page.
        for (slot, row) in self.comparison.rows.iter().enumerate() {
            if decisions.get(&slot) != Some(&false) {
                marks.insert(key(&chapters[row.remote_index])?);
            }
        }
        let scope = Baseline::scope(&self.local, &self.client)?;
        Ok(Baseline {
            scope,
            marks,
            unknown: false,
        })
    }

    fn apply_local(
        &self,
        conn: &Connection,
        decisions: &BTreeMap<usize, bool>,
        base: &Baseline,
    ) -> Result<PersonalStatus, String> {
        self.current(conn)?;
        // Preserve pending work unrelated to the selected flags. The ordinary
        // chapter trigger can mark this transaction dirty as it writes.
        let dirty: bool = conn
            .query_row(
                "SELECT dirty FROM personal_sync WHERE singleton=1",
                [],
                |row| row.get(0),
            )
            .map_err(|_| STORAGE)?;
        for (&slot, &desired) in decisions {
            let item = &self.comparison.rows[slot];
            if item.local != desired
                && conn
                    .execute(
                        "UPDATE chapters SET bookmarked=?1
                 WHERE book_id=?2 AND ordinal=?3 AND bookmarked=?4",
                        params![desired, item.book_id, item.ordinal, item.local],
                    )
                    .map_err(|_| STORAGE)?
                    != 1
            {
                return Err(CHANGED.into());
            }
        }
        base.store(conn, self.comparison.rows.len() - decisions.len())?;
        self.lease.check()?;
        if conn
            .execute(
                "UPDATE personal_sync SET revision=revision+1,dirty=?1
             WHERE singleton=1 AND revision=?2",
                params![dirty, self.local.status.revision],
            )
            .map_err(|_| STORAGE)?
            != 1
        {
            return Err(CHANGED.into());
        }
        Ok(read(conn, None)?.status)
    }
}

pub fn review_bookmarks(
    db: &str,
    revision: i64,
    approved_url: &str,
    offset: u32,
) -> Result<PersonalBookmarkReview, String> {
    let start = offset as usize;
    if start >= MAX_MARKS || !start.is_multiple_of(PAGE) {
        return Err(INVALID.into());
    }
    let review = Review::fetch(db, revision, approved_url)?;
    let mut choices = Vec::with_capacity(PAGE);
    for (slot, item) in review
        .comparison
        .rows
        .iter()
        .enumerate()
        .skip(start)
        .take(PAGE)
    {
        choices.push(PersonalBookmarkDifference {
            slot: slot as u32,
            book: item.book.to_string(),
            chapter: item.chapter.clone(),
            number: item.ordinal.checked_add(1).ok_or(INVALID)?,
            local: item.local,
            remote: item.remote,
        });
    }
    Ok(PersonalBookmarkReview {
        preview_id: review.token,
        total: review.comparison.rows.len() as u32,
        choices,
    })
}

pub fn resolve_bookmarks(
    db: &str,
    revision: i64,
    approved_url: &str,
    preview_id: &str,
    keep: Vec<u32>,
    remove: Vec<u32>,
) -> Result<PersonalStatus, String> {
    if preview_id.len() != 64 || !preview_id.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err(CHANGED.into());
    }
    if !(1..=PAGE).contains(&keep.len().saturating_add(remove.len())) {
        return Err(INVALID.into());
    }
    let mut decisions = BTreeMap::new();
    for (slots, value) in [(keep, true), (remove, false)] {
        for slot in slots {
            let index = slot as usize;
            if index >= MAX_MARKS || decisions.insert(index, value).is_some() {
                return Err(INVALID.into());
            }
        }
    }
    let first = *decisions.keys().next().ok_or(INVALID)?;
    let last = *decisions.keys().next_back().ok_or(INVALID)?;
    if first / PAGE != last / PAGE {
        return Err(INVALID.into());
    }
    let review = Review::fetch(db, revision, approved_url)?;
    if preview_id != review.token || last >= review.comparison.rows.len() {
        return Err(CHANGED.into());
    }
    let previous = review.existing.version.ok_or(CHANGED)?;
    let base = review.baseline(&decisions)?;
    let mut update: Option<Value> = None;
    for (&slot, &desired) in &decisions {
        let item = &review.comparison.rows[slot];
        if item.remote != desired {
            // Patch only selected flags in the provider's own document. A
            // bookmark decision must never publish unrelated local edits.
            let payload = update.get_or_insert_with(|| review.existing.document.clone());
            payload["chapters"][item.remote_index]["bookmark"] = Value::Bool(desired);
        }
    }
    let wrote_remote = update.is_some();
    if let Some(mut payload) = update {
        let stamp = now()?.max(previous.checked_add(1).ok_or(LIMIT)?);
        if stamp >= super::super::MAX_TIME {
            return Err(LIMIT.into());
        }
        payload["timestamp"] = json!(stamp);
        payload["deviceId"] = json!("NextReader");
        if serde_json::to_vec(&payload).map_err(|_| INVALID)?.len() > MAX - 1024 {
            return Err(LIMIT.into());
        }
        transaction(db, Deferred, |conn| review.current(conn))?;
        review.lease.check()?;
        review.client.save(&payload, Some(previous), stamp)?;
    }
    transaction(db, Immediate, |conn| {
        review.apply_local(conn, &decisions, &base)
    })
    .map_err(|error| {
        if wrote_remote {
            "personal.uncertain".into()
        } else {
            error
        }
    })
}

#[test]
fn unrelated_tombstones_do_not_reinstate_a_locally_cleared_bookmark() {
    use crate::data::sqlite::SqliteLibrary;

    let mut library = SqliteLibrary::open(":memory:").expect("private library");
    let tx = library
        .connection()
        .transaction()
        .expect("sync transaction");
    tx.execute_batch(
        "INSERT INTO books(id,digest,title,author,chapter_count,favorite)
         VALUES(7,zeroblob(32),'Voyage','Writer',1,1);
         INSERT INTO chapters(book_id,ordinal,title,body,bookmarked)
         VALUES(7,0,'Arrival','A sail.',0);",
    )
    .expect("local removal");
    let options = PersonalSelection::default();
    let local = manifest::project(&tx, &options).expect("outgoing changes");
    let chapter = &local["chapters"][0];
    let base = Baseline {
        scope: [0; 32],
        marks: BTreeSet::from([key(chapter).expect("previously shared bookmark")]),
        unknown: false,
    };
    let mut remote = json!({
        "chapters":[chapter],
        "tombstones":[
            {"itemType":"CHAPTER","globalId":chapter["bookGlobalId"]},
            {"itemType":"BOOK","globalId":chapter["globalId"]}
        ]
    });
    remote["chapters"][0]["bookmark"] = json!(true);
    remote["chapters"][0]["read"] = json!(true);
    let (mut combined, _) = merge::combine(&remote, local.clone(), None, None).expect("merge");
    let plan = base.plan(&local, &remote, &mut combined).expect("review");
    assert_eq!(combined["chapters"][0]["bookmark"], true);
    plan.prepare_local(&tx, &mut remote).expect("hold removal");
    manifest::apply(&tx, &remote, &options).expect("apply unrelated change");
    let state: (bool, bool, u32) = tx
        .query_row(
            "SELECT bookmarked,was_read,(SELECT conflicts FROM personal_bookmark_base WHERE singleton=1)
             FROM chapters WHERE book_id=7 AND ordinal=0",
            [],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )
        .expect("retained local edit");
    assert_eq!(state, (false, true, 1));
}
