//! Explicit upload of a reviewed local glossary. Remote upserts never modify
//! reading rules. No connection or read transaction is held across HTTP.
use super::{glossary_row, upsert_terms};
use crate::{
    data::{community::*, reading_rules, sqlite::SqliteLibrary},
    domain::{
        community::CommunityGlossaryDraft,
        reading_rules::{MAX_RULES, RuleKind, TextRule, validate_edit},
    },
};
use std::collections::{BTreeMap, HashSet};

// Even escaped control characters in every term, note and 4 KiB title fit
// the request budget at these local limits. HTTP checks serialized bytes too.
const TERMS_PER_BATCH: usize = 50;

type Titles = BTreeMap<u32, String>;

fn titles(db: &str, revision: i64) -> Result<Titles> {
    let mut store = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let tx = store.connection().transaction().map_err(|_| STORAGE)?;
    if reading_rules::revision_in(&tx).map_err(|_| STORAGE)? != revision {
        return Err(STALE.into());
    }
    let mut titles = Titles::new();
    {
        let mut query = tx
            .prepare_cached(
                "SELECT id, CASE WHEN octet_length(title) <= 4096 THEN title END
                 FROM books WHERE id IN (
                    SELECT book_id FROM reading_rules
                    WHERE kind='glossary' AND book_id IS NOT NULL LIMIT ?1
                 )",
            )
            .map_err(|_| STORAGE)?;
        let rows = query
            .query_map([MAX_RULES as u32], |row| {
                Ok((row.get(0)?, row.get::<_, Option<String>>(1)?))
            })
            .map_err(|_| STORAGE)?;
        for row in rows {
            let (id, title) = row.map_err(|_| STORAGE)?;
            let title = title.ok_or(LIMIT)?;
            if title.trim().is_empty() {
                return Err(INVALID.into());
            }
            titles.insert(id, title);
        }
    }
    tx.commit().map_err(|_| STORAGE)?;
    Ok(titles)
}

fn prepare(entries: Vec<TextRule>, titles: &Titles) -> Result<Vec<Value>> {
    let mut seen = HashSet::with_capacity(entries.len());
    let mut rows = Vec::with_capacity(entries.len());
    for rule in entries {
        validate_edit(&rule).map_err(|_| "community.term")?;
        // Local matching retains whitespace. The service trims it, so two
        // valid rules can otherwise address the same remote row.
        if !seen.insert((rule.book_id, rule.source.trim().to_owned())) {
            return Err("community.conflict".into());
        }
        let (book_key, book_title) = match rule.book_id {
            Some(id) => (format!("book-{id}"), titles.get(&id).ok_or(STALE)?.clone()),
            None => (String::new(), String::new()),
        };
        rows.push(glossary_row(&CommunityGlossaryDraft {
            book_key,
            book_title,
            source_term: rule.source,
            target_term: rule.target,
            term_type: rule.term_type.key().into(),
            notes: rule.note,
            is_public: false,
        })?);
    }
    Ok(rows)
}

pub fn sync_reading_glossary(
    db: &str,
    revision: i64,
    config_revision: i64,
    approved_url: String,
) -> Result<i64> {
    let state = reading_rules::load(db).map_err(|_| STORAGE)?;
    if state.revision != revision {
        return Err(STALE.into());
    }
    let entries = state
        .rules
        .into_iter()
        .filter(|r| r.kind == RuleKind::Glossary)
        .collect::<Vec<_>>();
    if entries.is_empty() {
        return Ok(0);
    }
    let mut client = Client::new(db)?;
    if client.config.revision != config_revision {
        return Err(STALE.into());
    }
    if approved_url != client.endpoint(Role::Auth, false)?.url {
        return Err(ORIGIN.into());
    }
    let approved_titles = titles(db, revision)?;
    let mut rows = prepare(entries, &approved_titles)?;
    // Validate the entire selection before any refresh or write.
    client.prepare(true)?;
    let user = client.user()?;
    // Linked books can be renamed independently of the rules revision.
    if titles(db, revision)? != approved_titles {
        return Err(STALE.into());
    }
    let mut accepted = 0;
    for batch in rows.chunks_mut(TERMS_PER_BATCH) {
        for row in batch.iter_mut() {
            row["user_id"] = json!(user);
        }
        let payload = Value::Array(batch.iter_mut().map(Value::take).collect());
        if let Err(error) = upsert_terms(&client, payload) {
            return Err(if accepted > 0 { PARTIAL.into() } else { error });
        }
        accepted += batch.len() as i64;
        if titles(db, revision).map_err(|_| PARTIAL)? != approved_titles {
            return Err(PARTIAL.into());
        }
    }
    Ok(accepted)
}
