//! Explicit upload of a reviewed local glossary. Remote upserts never modify
//! reading rules. No connection or read transaction is held across HTTP.
use super::{glossary_row, upsert_terms};
use crate::{
    data::{community::*, reading_rules, sqlite::SqliteLibrary},
    domain::{
        community::{CommunityGlossaryDraft, GlossaryUploadReview, GlossaryUploadTerm, validation},
        hex_digest,
        reading_rules::{MAX_RULES, RuleKind, TextRule, validate_edit},
    },
};
use sha2::{Digest, Sha256};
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

struct Term {
    id: String,
    enabled: bool,
    row: Value,
}

impl Term {
    fn into_review(self) -> GlossaryUploadTerm {
        // Use the actual private wire values, including defaults and trims.
        GlossaryUploadTerm {
            id: self.id,
            enabled: self.enabled,
            book_key: text(&self.row, "book_key"),
            book_title: text(&self.row, "book_title"),
            source_term: text(&self.row, "source_term"),
            target_term: text(&self.row, "target_term"),
            term_type: text(&self.row, "term_type"),
            notes: text(&self.row, "notes"),
        }
    }
}

fn entries(db: &str, revision: i64) -> Result<Vec<TextRule>> {
    let state = reading_rules::load(db).map_err(|_| STORAGE)?;
    if state.revision != revision {
        return Err(STALE.into());
    }
    Ok(state
        .rules
        .into_iter()
        .filter(|rule| rule.kind == RuleKind::Glossary)
        .collect())
}

fn prepare(entries: Vec<TextRule>, titles: &Titles) -> Result<Vec<Term>> {
    let mut terms = Vec::with_capacity(entries.len());
    for rule in entries {
        validate_edit(&rule).map_err(|_| "community.term")?;
        let (book_key, book_title) = match rule.book_id {
            Some(id) => (format!("book-{id}"), titles.get(&id).ok_or(STALE)?.clone()),
            None => (String::new(), String::new()),
        };
        let row = glossary_row(&CommunityGlossaryDraft {
            book_key,
            book_title,
            source_term: rule.source,
            target_term: rule.target,
            term_type: rule.term_type.key().into(),
            notes: rule.note,
            is_public: false,
        })?;
        terms.push(Term {
            id: rule.id,
            enabled: rule.enabled,
            row,
        });
    }
    Ok(terms)
}

fn private_rows(terms: Vec<Term>, mut selected: Option<HashSet<String>>) -> Result<Vec<Value>> {
    let mut rows = Vec::new();
    for term in terms {
        if selected.as_mut().is_none_or(|ids| ids.remove(&term.id)) {
            rows.push(term.row);
        }
    }
    if selected.is_some_and(|ids| !ids.is_empty()) {
        return Err(REJECTED.into());
    }
    // Local matching retains whitespace. Compare service keys after trimming
    // and after selection so either conflicting rule can be sent by itself.
    let mut seen = HashSet::with_capacity(rows.len());
    for row in &rows {
        let key = field(row, "book_key").ok_or(INVALID)?;
        let source = field(row, "source_term").ok_or(INVALID)?;
        if !seen.insert((key, source)) {
            return Err("community.conflict".into());
        }
    }
    Ok(rows)
}

fn destination<'a>(db: &'a str, config_revision: i64, approved_url: &str) -> Result<Client<'a>> {
    let client = Client::new(db)?;
    if client.config.revision != config_revision {
        return Err(STALE.into());
    }
    if approved_url != client.endpoint(Role::Auth, false)?.url {
        return Err(ORIGIN.into());
    }
    Ok(client)
}

struct Reviewed<'a> {
    client: Client<'a>,
    approval: String,
    account: String,
    titles: Titles,
    terms: Vec<Term>,
}

fn account_label(client: &Client<'_>) -> Result<String> {
    let session = client.session().ok_or(SIGNED_OUT)?;
    let email = validation::email(&session.email).ok().filter(|email| {
        !email.chars().any(|c| matches!(c, '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}'))
    });
    let label = email.unwrap_or(&session.user_id);
    if label == session.access_token || label == session.refresh_token {
        return Err(INVALID.into());
    }
    Ok(label.to_owned())
}

// Do not call prepare(true) here. Even an expired session can be reviewed
// offline. Only the exact reviewed session may be refreshed after consent.
fn reviewed<'a>(
    db: &'a str,
    revision: i64,
    config_revision: i64,
    approved_url: &str,
) -> Result<Reviewed<'a>> {
    let mut client = destination(db, config_revision, approved_url)?;
    client.vault = Some(session::Vault::load(&client)?);
    let account = account_label(&client)?;
    let stamp = client.vault.as_ref().and_then(|v| v.stamp).ok_or(STALE)?;
    let entries = entries(db, revision)?;
    let titles = titles(db, revision)?;
    let terms = prepare(entries, &titles)?;
    let mut digest = Sha256::new()
        .chain_update(b"nextreader/private-glossary/v1\0")
        .chain_update(revision.to_be_bytes())
        .chain_update(config_revision.to_be_bytes())
        .chain_update(stamp);
    // Each JSON tuple is self-delimiting. Never hash the raw session or
    // serialize credentials into a review, and retain no cross-call state.
    let scope = (db, approved_url, client.user()?, &account);
    digest.update(serde_json::to_vec(&scope).map_err(|_| INVALID)?);
    for (id, title) in &titles {
        digest.update(serde_json::to_vec(&(id, title)).map_err(|_| INVALID)?);
    }
    for term in &terms {
        let fields = (&term.id, term.enabled, &term.row);
        digest.update(serde_json::to_vec(&fields).map_err(|_| INVALID)?);
    }
    client.current()?;
    Ok(Reviewed {
        client,
        approval: hex_digest(&digest.finalize()),
        account,
        titles,
        terms,
    })
}

pub fn review_reading_glossary(
    db: &str,
    revision: i64,
    config_revision: i64,
    approved_url: String,
) -> Result<GlossaryUploadReview> {
    let review = reviewed(db, revision, config_revision, &approved_url)?;
    Ok(GlossaryUploadReview {
        approval: review.approval,
        account: review.account,
        terms: review.terms.into_iter().map(Term::into_review).collect(),
    })
}

pub fn upload_reviewed_glossary(
    db: &str,
    revision: i64,
    config_revision: i64,
    approved_url: String,
    approval: String,
    selected: Vec<String>,
) -> Result<i64> {
    if !crate::domain::valid_position_revision(&approval)
        || !(1..=MAX_RULES).contains(&selected.len())
    {
        return Err(REJECTED.into());
    }
    let mut ids = HashSet::with_capacity(selected.len());
    for id in selected {
        if id.is_empty() || id.len() > 384 || id.encode_utf16().count() > 128 || !ids.insert(id) {
            return Err(REJECTED.into());
        }
    }
    let review = reviewed(db, revision, config_revision, &approved_url)?;
    if approval != review.approval {
        return Err(STALE.into());
    }
    let rows = private_rows(review.terms, Some(ids))?;
    let mut client = review.client;
    if client.session().is_some_and(session::Session::expiring) {
        if titles(db, revision)? != review.titles {
            return Err(STALE.into());
        }
        // refresh checks the original stamp before contact and enforces the
        // same account on renewal. Never reload an unrelated session here.
        client.vault = session::refresh(&client)?;
        if account_label(&client)? != review.account {
            return Err(STALE.into());
        }
    }
    upload(&client, revision, &review.titles, rows)
}

pub fn sync_reading_glossary(
    db: &str,
    revision: i64,
    config_revision: i64,
    approved_url: String,
) -> Result<i64> {
    let entries = entries(db, revision)?;
    if entries.is_empty() {
        return Ok(0);
    }
    let mut client = destination(db, config_revision, &approved_url)?;
    let approved_titles = titles(db, revision)?;
    let rows = private_rows(prepare(entries, &approved_titles)?, None)?;
    client.prepare(true)?;
    upload(&client, revision, &approved_titles, rows)
}

fn upload(
    client: &Client<'_>,
    revision: i64,
    approved_titles: &Titles,
    mut rows: Vec<Value>,
) -> Result<i64> {
    let user = client.user()?;
    // Linked books can be renamed independently of the rules revision.
    if &titles(client.db, revision)? != approved_titles {
        return Err(STALE.into());
    }
    let mut accepted = 0;
    for batch in rows.chunks_mut(TERMS_PER_BATCH) {
        for row in batch.iter_mut() {
            row["user_id"] = json!(user);
        }
        // Client::insert checks the config and vault stamp before and after
        // every request. Never retry a batch whose response may have raced.
        let payload = Value::Array(batch.iter_mut().map(Value::take).collect());
        if let Err(error) = upsert_terms(client, payload) {
            return Err(if accepted > 0 { PARTIAL.into() } else { error });
        }
        accepted += batch.len() as i64;
        if &titles(client.db, revision).map_err(|_| PARTIAL)? != approved_titles {
            return Err(PARTIAL.into());
        }
    }
    Ok(accepted)
}
