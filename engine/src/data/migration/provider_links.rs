//! Manage reviewed, local-only alternatives. Changing an active catalog still
//! requires the separate chapter mapping preview and migration transaction.
use super::{MigrationStore, db_error, revision, table_exists};
use crate::domain::migration::{
    MigrationOrigin, ProviderDraft, ProviderEdition, ProviderExternalId, ProviderMatch,
    ProviderReview, ProviderState, ProviderTarget,
    provider_links::{
        INVALID, LIMIT, MAX_EDITIONS, STALE, external, fingerprint, proposed, valid_key,
        validate_stored,
    },
    recovery::same_kind,
};
use rusqlite::{Connection, OptionalExtension, Params, params};
use std::collections::BTreeMap;

const DAMAGED: &str = "profile.damaged";
const MAX_MATCHES: usize = 64;
type Matches = BTreeMap<(u32, String), ProviderMatch>;

pub(super) fn store(db: &str) -> Result<MigrationStore, String> {
    if db.is_empty() {
        return Err(INVALID.into());
    }
    Ok(MigrationStore(db.to_owned()))
}

pub(super) fn identity(conn: &Connection, id: u32) -> Result<(Vec<u8>, u32), String> {
    if id == 0 {
        return Err(INVALID.into());
    }
    let digest = conn
        .prepare_cached("SELECT CASE WHEN length(digest)=32 THEN digest END FROM books WHERE id=?")
        .map_err(db_error)?
        .query_row([id], |r| r.get::<_, Option<Vec<u8>>>(0))
        .optional()
        .map_err(db_error)?
        .ok_or(STALE)?
        .ok_or(DAMAGED)?;
    Ok((digest, revision(conn, id)?))
}

fn identifiers(edition: &ProviderEdition) -> impl Iterator<Item = (String, &str)> {
    let urls = edition.source_id.iter().flat_map(move |source| {
        edition
            .book_url
            .iter()
            .chain(&edition.aliases)
            .map(move |url| (format!("url:{source}"), url.as_str()))
    });
    let ids = edition
        .external_ids
        .iter()
        .map(|id| (id.scheme.clone(), id.value.as_str()));
    urls.chain(ids)
}

pub(in crate::data) fn stored(conn: &Connection, id: u32) -> Result<Option<ProviderState>, String> {
    let Some((work_key, revision)) = conn
        .prepare_cached("SELECT work_key,revision FROM provider_works WHERE book_id=?")
        .map_err(db_error)?
        .query_row([id], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()
        .map_err(db_error)?
    else {
        return Ok(None);
    };
    let mut statement = conn
        .prepare_cached(
            "SELECT e.edition_key,e.kind,e.title,e.language,e.translation_group,e.preferred,
                e.local_book_id,i.namespace,i.value
         FROM provider_editions e LEFT JOIN provider_identifiers i USING(book_id,edition_key)
         WHERE e.book_id=? ORDER BY e.ordinal,i.ordinal LIMIT 545",
        )
        .map_err(db_error)?;
    let mut rows = statement.query([id]).map_err(db_error)?;
    let mut editions = Vec::<ProviderEdition>::new();
    while let Some(row) = rows.next().map_err(db_error)? {
        let key: String = row.get(0).map_err(db_error)?;
        if editions.last().is_none_or(|edition| edition.key != key) {
            if editions.len() >= MAX_EDITIONS {
                return Err(DAMAGED.into());
            }
            editions.push(ProviderEdition {
                key,
                kind: row.get(1).map_err(db_error)?,
                title: row.get(2).map_err(db_error)?,
                language: row.get(3).map_err(db_error)?,
                translation_group: row.get(4).map_err(db_error)?,
                preferred: row.get(5).map_err(db_error)?,
                local_book_id: row.get(6).map_err(db_error)?,
                source_id: None,
                book_url: None,
                aliases: Vec::new(),
                external_ids: Vec::new(),
            });
        }
        let Some(namespace) = row.get::<_, Option<String>>(7).map_err(db_error)? else {
            continue;
        };
        let edition = editions.last_mut().ok_or(DAMAGED)?;
        let value: String = row.get(8).map_err(db_error)?;
        if let Some(source) = namespace.strip_prefix("url:") {
            match &edition.source_id {
                None => {
                    edition.source_id = Some(source.into());
                    edition.book_url = Some(value);
                }
                Some(current) if current == source => edition.aliases.push(value),
                Some(_) => return Err(DAMAGED.into()),
            }
        } else {
            edition.external_ids.push(ProviderExternalId {
                scheme: namespace,
                value,
            });
        }
    }
    let state = ProviderState {
        book_id: id,
        work_key,
        revision,
        editions,
    };
    validate_stored(&state).map_err(|_| DAMAGED)?;
    Ok(Some(state))
}

fn current(conn: &Connection, id: u32, digest: &[u8]) -> Result<ProviderState, String> {
    if table_exists(conn, "provider_works").map_err(db_error)?
        && let Some(state) = stored(conn, id)?
    {
        return Ok(state);
    }
    // Only the first approved write pins this identity. A migration changes
    // the active-source digest but never the key of a linked work.
    Ok(ProviderState {
        book_id: id,
        work_key: fingerprint(b"nextreader/provider-work/v1\0", &(id, digest))?,
        revision: 0,
        editions: Vec::new(),
    })
}

pub fn provider_links(db: &str, book_id: u32) -> Result<ProviderState, String> {
    store(db)?.read(|conn| current(conn, book_id, &identity(conn, book_id)?.0))
}

fn target(
    conn: &Connection,
    state: &ProviderState,
    owner: Option<&MigrationOrigin>,
    edition: &ProviderEdition,
) -> Result<ProviderTarget, String> {
    let (local, ambiguous) = match super::recovery::provider_id(conn, edition) {
        Ok(id) => (id, false),
        // Multiple aliases point at distinct saved copies. Never pick one
        // silently or replace the active catalog under that ambiguity.
        Err(code) if code == INVALID => (None, true),
        Err(error) => return Err(error),
    };
    let active = local == Some(state.book_id);
    let canonical =
        owner.is_some_and(|o| o.source_id == edition.source_id && o.book_url == edition.book_url);
    let can_switch = owner.is_some()
        && !ambiguous
        && edition.source_id.is_some()
        && !canonical
        && (local.is_none() || active)
        && same_kind(state, owner, &edition.kind);
    Ok(ProviderTarget {
        key: edition.key.clone(),
        local_book_id: local,
        active,
        ambiguous,
        can_switch,
    })
}

pub fn provider_targets(
    db: &str,
    book_id: u32,
    work_key: &str,
    revision: u32,
) -> Result<Vec<ProviderTarget>, String> {
    if !valid_key(work_key) {
        return Err(INVALID.into());
    }
    store(db)?.read(|conn| {
        let state = current(conn, book_id, &identity(conn, book_id)?.0)?;
        if state.revision != revision || state.work_key != work_key {
            return Err(STALE.into());
        }
        let owner = super::origin(conn, book_id)?;
        let mut editions = state.editions.iter().collect::<Vec<_>>();
        // Preserve the saved order for ties. Preference is presentation
        // priority, never an instruction to fetch or migrate on opening.
        editions.sort_by_cached_key(|row| {
            (
                !row.preferred,
                &row.kind,
                &row.language,
                row.translation_group.to_lowercase(),
            )
        });
        editions
            .into_iter()
            .map(|edition| target(conn, &state, owner.as_ref(), edition))
            .collect()
    })
}

pub(super) fn bind_review(
    conn: &Connection,
    draft: &super::MigrationDraft,
    owner: &MigrationOrigin,
    review: &mut super::MigrationPlan,
) -> Result<(), String> {
    if !table_exists(conn, "provider_works").map_err(db_error)? {
        return Ok(());
    }
    let Some(state) = stored(conn, draft.book_id)? else {
        return Ok(());
    };
    let target_book = &draft.target;
    if let Some(edition) = state.editions.iter().find(|row| {
        row.source_id.as_ref() == Some(&target_book.source_id)
            && (row.book_url.as_ref() == Some(&target_book.book_url)
                || row.aliases.contains(&target_book.book_url))
    }) {
        let route = target(conn, &state, Some(owner), edition)?;
        if route.ambiguous
            || route.local_book_id.is_some_and(|id| id != state.book_id)
            || !same_kind(&state, Some(owner), &edition.kind)
        {
            return Err(INVALID.into());
        }
    }
    // Changing even an alias or the edition kind while the review is open
    // invalidates the plan. Profiles without editions retain the old tokens.
    review.token = fingerprint(
        b"nextreader/provider-migration/v1\0",
        &(&review.token, state),
    )?;
    Ok(())
}

fn collect(
    conn: &Connection,
    matches: &mut Matches,
    sql: &str,
    args: impl Params,
) -> Result<(), String> {
    let mut query = conn.prepare_cached(sql).map_err(db_error)?;
    let mut rows = query.query(args).map_err(db_error)?;
    while let Some(row) = rows.next().map_err(db_error)? {
        let item = ProviderMatch {
            book_id: row.get(0).map_err(db_error)?,
            key: row.get(1).map_err(db_error)?,
            kind: row.get(2).map_err(db_error)?,
            title: row.get(3).map_err(db_error)?,
        };
        matches.insert((item.book_id, item.key.clone()), item);
        if matches.len() > MAX_MATCHES {
            return Err(LIMIT.into());
        }
    }
    Ok(())
}

fn lookup(
    conn: &Connection,
    matches: &mut Matches,
    namespace: &str,
    value: &str,
    exclude: u32,
) -> Result<(), String> {
    collect(
        conn,
        matches,
        "SELECT e.book_id,e.edition_key,e.kind,e.title
         FROM provider_identifiers i JOIN provider_editions e USING(book_id,edition_key)
         WHERE i.namespace=? AND i.value=? AND i.book_id<>? LIMIT 65",
        params![namespace, value, exclude],
    )
}

pub fn resolve_external_id(
    db: &str,
    scheme: &str,
    value: &str,
) -> Result<Vec<ProviderMatch>, String> {
    let id = external(scheme, value)?;
    store(db)?.read(|conn| {
        let mut matches = Matches::new();
        if table_exists(conn, "provider_works").map_err(db_error)? {
            lookup(conn, &mut matches, &id.scheme, &id.value, 0)?;
        }
        Ok(matches.into_values().collect())
    })
}

fn review(conn: &Connection, draft: ProviderDraft) -> Result<ProviderReview, String> {
    let owner = draft.book_id;
    let active = identity(conn, owner)?;
    let before = current(conn, owner, &active.0)?;
    let state = proposed(&before, draft)?;
    let indexed = table_exists(conn, "provider_works").map_err(db_error)?;
    let legacy = table_exists(conn, "legacy_books").map_err(db_error)?;
    let mut matches = Matches::new();
    let mut targets = Vec::new();
    for edition in &state.editions {
        if let Some(id) = edition.local_book_id {
            targets.push((id, identity(conn, id)?));
            collect(
                conn,
                &mut matches,
                "SELECT id,'',?1,substr(title,1,512) FROM books WHERE id=?2 AND id<>?3",
                params![edition.kind, id, owner],
            )?;
            if indexed {
                collect(
                    conn,
                    &mut matches,
                    "SELECT book_id,edition_key,kind,title FROM provider_editions
                     WHERE local_book_id=? AND book_id<>? LIMIT 65",
                    params![id, owner],
                )?;
            }
        }
        for (namespace, value) in identifiers(edition) {
            if indexed {
                lookup(conn, &mut matches, &namespace, value, owner)?;
            }
            let Some(source) = namespace.strip_prefix("url:") else {
                continue;
            };
            collect(
                conn,
                &mut matches,
                "SELECT b.id,'',?1,substr(b.title,1,512)
                 FROM linked_books l JOIN books b ON b.id=l.book_id
                 WHERE l.source_id=?2 AND l.book_url=?3 AND b.id<>?4",
                params![edition.kind, source, value, owner],
            )?;
            if legacy && let Ok(source_id) = source.parse::<i64>() {
                collect(
                    conn,
                    &mut matches,
                    "SELECT b.id,'',?1,substr(b.title,1,512)
                     FROM legacy_books l JOIN books b ON b.id=l.book_id
                     WHERE l.source_id=?2 AND l.book_key=?3 AND b.id<>?4",
                    params![edition.kind, source_id, value, owner],
                )?;
            }
        }
    }
    let matches: Vec<_> = matches.into_values().collect();
    let token = fingerprint(
        b"nextreader/provider-review/v1\0",
        &(before, active, targets, &state, &matches),
    )?;
    Ok(ProviderReview {
        token,
        state,
        matches,
    })
}

pub fn preview_provider_links(db: &str, draft: ProviderDraft) -> Result<ProviderReview, String> {
    store(db)?.read(|conn| review(conn, draft))
}

pub fn apply_provider_links(
    db: &str,
    draft: ProviderDraft,
    token: &str,
) -> Result<ProviderState, String> {
    if !valid_key(token) {
        return Err(STALE.into());
    }
    store(db)?.write(|conn| {
        let review = review(conn, draft)?;
        if token != review.token {
            return Err(STALE.into());
        }
        let mut state = review.state;
        state.revision = state.revision.checked_add(1).ok_or(LIMIT)?;
        write(conn, &state)?;
        Ok(state)
    })
}

/// The caller owns an immediate transaction and the review or restore guard.
pub(in crate::data) fn write(conn: &Connection, state: &ProviderState) -> Result<(), String> {
    if conn.is_autocommit() {
        return Err(INVALID.into());
    }
    validate_stored(state)?;
    let id = state.book_id;
    let changed = conn
        .execute(
            "INSERT INTO provider_works(book_id,work_key,revision) VALUES(?1,?2,?3)
         ON CONFLICT(book_id) DO UPDATE SET revision=excluded.revision
         WHERE provider_works.work_key=excluded.work_key
           AND provider_works.revision+1=excluded.revision",
            params![id, state.work_key, state.revision],
        )
        .map_err(db_error)?;
    if changed != 1 {
        return Err(STALE.into());
    }
    conn.execute("DELETE FROM provider_editions WHERE book_id=?", [id])
        .map_err(db_error)?;
    let mut insert = conn
        .prepare_cached(
            "INSERT INTO provider_editions(book_id,edition_key,ordinal,kind,title,language,
            translation_group,preferred,local_book_id) VALUES(?,?,?,?,?,?,?,?,?)",
        )
        .map_err(db_error)?;
    let mut index = conn
        .prepare_cached(
            "INSERT INTO provider_identifiers(book_id,edition_key,ordinal,namespace,value)
         VALUES(?,?,?,?,?)",
        )
        .map_err(db_error)?;
    for (position, edition) in state.editions.iter().enumerate() {
        insert
            .execute(params![
                id,
                edition.key,
                position as u32,
                edition.kind,
                edition.title,
                edition.language,
                edition.translation_group,
                edition.preferred,
                edition.local_book_id,
            ])
            .map_err(db_error)?;
        for (ordinal, (namespace, value)) in identifiers(edition).enumerate() {
            index
                .execute(params![id, edition.key, ordinal as u32, namespace, value])
                .map_err(db_error)?;
        }
    }
    Ok(())
}
