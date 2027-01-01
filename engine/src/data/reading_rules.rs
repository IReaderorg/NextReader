//! SQLite reading rules and per-device translation settings.
use super::{
    feature_preferences,
    sqlite::{SqliteLibrary, db_error},
};
use crate::domain::{
    reading_preferences::{ReadingPreferences, ReadingServer, SavedTranslationModel},
    reading_rules::{self, MAX_RULES, RuleKind, TermType, TextRule},
};
use rusqlite::{Connection, OptionalExtension, Row, TransactionBehavior, params};
use serde::{Deserialize, Deserializer};
use serde_json::value::RawValue;
use std::collections::HashSet;

pub(super) const FEATURE_KEY: &str = "translation.settings.v1";
const STALE: &str = "rules.stale";
const FULL: &str = "rules.limit";
const STORAGE: &str = "rules.storage";
const SERVER: &str = "rules.server";

fn entry(row: &Row<'_>) -> rusqlite::Result<TextRule> {
    let unknown = |index| {
        rusqlite::Error::FromSqlConversionFailure(
            index,
            rusqlite::types::Type::Text,
            "Unknown reading rule type.".into(),
        )
    };
    Ok(TextRule {
        id: row.get(0)?,
        book_id: row.get(1)?,
        kind: RuleKind::from_key(&row.get::<_, String>(2)?).ok_or_else(|| unknown(2))?,
        source: row.get(3)?,
        target: row.get(4)?,
        enabled: row.get(5)?,
        match_case: row.get(6)?,
        is_regex: row.get(7)?,
        term_type: TermType::from_key(&row.get::<_, String>(8)?).ok_or_else(|| unknown(8))?,
        note: row.get(9)?,
    })
}

// A nullable "all books" predicate prevents an indexed seek for a single
// book. Merge the two disjoint scopes in editor order on open and preload.
const BOOK_RULES: &str =
    "SELECT id,book_id,kind,source,target,enabled,match_case,is_regex,term_type,note,ordinal
     FROM reading_rules WHERE book_id IS NULL
     UNION ALL
     SELECT id,book_id,kind,source,target,enabled,match_case,is_regex,term_type,note,ordinal
     FROM reading_rules WHERE book_id=?1
     ORDER BY ordinal,id LIMIT ?2";

/// All rules for editing and export, or just globals and one book for reading.
pub(crate) fn rules_in(conn: &Connection, book_id: Option<u32>) -> Result<Vec<TextRule>, String> {
    let mut statement = conn
        .prepare_cached(if book_id.is_some() {
            BOOK_RULES
        } else {
            "SELECT id,book_id,kind,source,target,enabled,match_case,is_regex,term_type,note
             FROM reading_rules ORDER BY ordinal,id LIMIT ?1"
        })
        .map_err(db_error)?;
    let limit = (MAX_RULES + 1) as u32;
    let rows = match book_id {
        Some(id) => statement.query_map([id, limit], entry),
        None => statement.query_map([limit], entry),
    }
    .map_err(db_error)?
    .collect::<rusqlite::Result<Vec<_>>>()
    .map_err(db_error)?;
    if rows.len() > MAX_RULES {
        return Err(FULL.into());
    }
    Ok(rows)
}

#[test]
fn chapter_rules_seek_both_scopes_and_keep_editor_order() {
    let mut library = SqliteLibrary::open(":memory:").expect("library");
    let conn = library.connection();
    conn.execute_batch(
        "INSERT INTO books(id,digest,title,author,chapter_count) VALUES
            (1,zeroblob(32),'One','',1),(2,randomblob(32),'Two','',1);
         INSERT INTO reading_rules
            (id,ordinal,book_id,kind,source,target,enabled,match_case,is_regex,term_type,note)
         VALUES
            ('c',2,NULL,'replacement','sea','water',1,0,0,'custom',''),
            ('b',2,1,'glossary','bay','shore',0,0,0,'place',''),
            ('a',1,NULL,'filter','ad','',1,0,0,'custom',''),
            ('d',0,2,'replacement','red','blue',1,0,0,'custom','');",
    )
    .expect("interleaved rules");
    let all = rules_in(conn, None).expect("editor");
    assert_eq!(all.len(), 4);
    let scoped = rules_in(conn, Some(1)).expect("reader");
    assert_eq!(scoped, all[1..]);
    assert_eq!(scoped[1].id, "b");
    let plan = conn
        .prepare(&format!("EXPLAIN QUERY PLAN {BOOK_RULES}"))
        .expect("plan")
        .query_map([1, (MAX_RULES + 1) as u32], |row| row.get::<_, String>(3))
        .expect("steps")
        .collect::<rusqlite::Result<Vec<_>>>()
        .expect("plan details")
        .join("\n");
    assert_eq!(plan.matches("reading_rules_scope").count(), 2, "{plan}");
    assert!(!plan.contains("SCAN reading_rules"), "{plan}");
}

pub(crate) fn server_in(conn: &Connection) -> Result<Option<ReadingServer>, String> {
    conn.query_row(
        "SELECT endpoint,source,target,provider,model,prompt,tuning FROM reading_server",
        [],
        |row| {
            Ok(ReadingServer {
                endpoint: row.get(0)?,
                source: row.get(1)?,
                target: row.get(2)?,
                provider: row.get(3)?,
                model: row.get(4)?,
                prompt: row.get(5)?,
                tuning: row
                    .get::<_, Option<String>>(6)?
                    .map(|raw| {
                        serde_json::from_str(&raw).map_err(|error| {
                            rusqlite::Error::FromSqlConversionFailure(
                                6,
                                rusqlite::types::Type::Text,
                                Box::new(error),
                            )
                        })
                    })
                    .transpose()?,
            })
        },
    )
    .optional()
    .map_err(db_error)?
    .map(validate_server)
    .transpose()
}

fn update_server(conn: &Connection, server: &ReadingServer) -> Result<(), String> {
    conn.execute(
        "INSERT INTO reading_server(singleton,endpoint,source,target,provider,model,prompt,tuning)
         VALUES(1,?1,?2,?3,?4,?5,?6,?7)
         ON CONFLICT(singleton) DO UPDATE SET endpoint=excluded.endpoint,
         source=excluded.source,target=excluded.target,provider=excluded.provider,
         model=excluded.model,prompt=excluded.prompt,tuning=excluded.tuning",
        params![
            server.endpoint,
            server.source,
            server.target,
            server.provider,
            server.model,
            server.prompt,
            server
                .tuning
                .as_ref()
                .map(serde_json::to_string)
                .transpose()
                .map_err(|_| SERVER)?,
        ],
    )
    .map_err(db_error)?;
    Ok(())
}

fn saved_models(conn: &Connection) -> Result<Vec<SavedTranslationModel>, String> {
    let mut statement = conn
        .prepare(
            "SELECT provider,endpoint,model,context_tokens,paragraphs
             FROM translation_model_choices ORDER BY provider",
        )
        .map_err(db_error)?;
    let choices = statement
        .query_map([], |row| {
            Ok(SavedTranslationModel {
                provider: row.get(0)?,
                endpoint: row.get(1)?,
                model: row.get(2)?,
                context_tokens: row.get(3)?,
                paragraphs: row.get(4)?,
            })
        })
        .map_err(db_error)?;
    choices.collect::<rusqlite::Result<_>>().map_err(db_error)
}

fn forget_servers(conn: &Connection) -> Result<(), String> {
    conn.execute("DELETE FROM reading_server", [])
        .map_err(db_error)?;
    conn.execute("DELETE FROM translation_model_choices", [])
        .map_err(db_error)?;
    Ok(())
}

fn next_id(conn: &Connection) -> Result<String, String> {
    conn.query_row("SELECT lower(hex(randomblob(16)))", [], |r| r.get(0))
        .map_err(db_error)
}

fn book_exists(conn: &Connection, id: Option<u32>) -> Result<bool, String> {
    let Some(id) = id else { return Ok(true) };
    conn.prepare_cached("SELECT 1 FROM books WHERE id=?1")
        .map_err(db_error)?
        .exists([id])
        .map_err(db_error)
}

fn save(conn: &Connection, row: &TextRule) -> Result<(), String> {
    conn.prepare_cached(
        "INSERT INTO reading_rules
         (ordinal,id,book_id,kind,source,target,enabled,match_case,is_regex,term_type,note)
         VALUES((SELECT coalesce(max(ordinal)+1,0) FROM reading_rules),?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)
         ON CONFLICT(id) DO UPDATE SET book_id=excluded.book_id,kind=excluded.kind,
         source=excluded.source,target=excluded.target,enabled=excluded.enabled,
         match_case=excluded.match_case,is_regex=excluded.is_regex,term_type=excluded.term_type,note=excluded.note",
    ).map_err(db_error)?.execute(params![row.id,row.book_id,row.kind.key(),row.source,row.target,
        row.enabled,row.match_case,row.is_regex,row.term_type.key(),row.note]).map_err(db_error)?;
    Ok(())
}

fn bump(conn: &Connection, expected: Option<i64>) -> Result<(), String> {
    if conn
        .execute(
            "UPDATE reading_preferences SET revision=revision+1 WHERE ?1 IS NULL OR revision=?1",
            [expected],
        )
        .map_err(db_error)?
        != 1
    {
        return Err(STALE.into());
    }
    Ok(())
}

pub(crate) fn revision_in(conn: &Connection) -> Result<i64, String> {
    conn.query_row("SELECT revision FROM reading_preferences", [], |r| r.get(0))
        .map_err(|_| STORAGE.into())
}

/// A confirmed reset can still compare revisions when damaged rule or
/// provider rows prevent the editor from reading the full snapshot.
pub fn revision(db: &str) -> Result<i64, String> {
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    revision_in(library.connection())
}

fn public_error(error: String) -> String {
    if error.starts_with("rules.") {
        error
    } else {
        STORAGE.into()
    }
}

/// A read snapshot must agree with its revision. Writers acquire the lock
/// before comparing revisions, and return the snapshot of their own commit.
fn preferences(
    db: &str,
    expected: Option<i64>,
    change: impl FnOnce(&Connection) -> Result<(), String>,
) -> Result<ReadingPreferences, String> {
    let mut library = SqliteLibrary::open(db).map_err(public_error)?;
    let behavior = if expected.is_some() {
        TransactionBehavior::Immediate
    } else {
        TransactionBehavior::Deferred
    };
    let tx = library
        .connection()
        .transaction_with_behavior(behavior)
        .map_err(|_| STORAGE)?;
    if expected.is_some() {
        bump(&tx, expected).map_err(public_error)?;
        change(&tx).map_err(public_error)?;
        feature_preferences::mark_active(&tx, FEATURE_KEY).map_err(public_error)?;
    }
    let state = ReadingPreferences {
        saved_models: saved_models(&tx).map_err(public_error)?,
        revision: revision_in(&tx)?,
        rules: rules_in(&tx, None).map_err(public_error)?,
        server: server_in(&tx).map_err(public_error)?,
    };
    tx.commit().map_err(|_| STORAGE)?;
    Ok(state)
}

/// Count enabled and paused entries alike. Keep the local picker usable for
/// books without entries and avoid loading the whole shelf into Flutter.
pub fn books(
    db: &str,
    kind: RuleKind,
    query: &str,
    offset: u32,
) -> Result<Vec<reading_rules::RuleBook>, String> {
    if query.len() > 512 {
        return Err("rules.invalid".into());
    }
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let mut statement = library
        .connection()
        .prepare_cached(
            "SELECT b.id,substr(b.title,1,512),substr(b.author,1,256),coalesce(r.n,0) AS entries
         FROM books b LEFT JOIN
         (SELECT book_id,count(*) AS n FROM reading_rules WHERE kind=?1 GROUP BY book_id) r
         ON b.id=r.book_id
         WHERE ?2='' OR instr(lower(b.title), lower(?2))>0 OR instr(lower(b.author), lower(?2))>0
         ORDER BY entries DESC,b.title COLLATE NOCASE,b.id LIMIT 51 OFFSET ?3",
        )
        .map_err(|_| STORAGE)?;
    statement
        .query_map(params![kind.key(), query.trim(), offset], |row| {
            Ok(reading_rules::RuleBook {
                id: row.get(0)?,
                title: row.get(1)?,
                author: row.get(2)?,
                count: row.get(3)?,
            })
        })
        .map_err(|_| STORAGE)?
        .collect::<Result<Vec<_>, _>>()
        .map_err(|_| STORAGE.into())
}

pub fn load(db: &str) -> Result<ReadingPreferences, String> {
    preferences(db, None, |_| Ok(()))
}

/// Stage exactly the same ordered edit for a preview and a save. Generating
/// an ID is a local random SELECT; only put persists the resulting rule.
fn stage_edit(
    conn: &Connection,
    rows: &mut Vec<TextRule>,
    mut entry: TextRule,
) -> Result<usize, String> {
    let index = if entry.id.is_empty() {
        entry.id = next_id(conn)?;
        reading_rules::validate_edit(&entry)?;
        rows.push(entry);
        rows.len() - 1
    } else {
        let index = rows.iter().position(|v| v.id == entry.id).ok_or(STALE)?;
        let old = &rows[index];
        // A disabled, unsupported legacy pattern can still be renamed
        // or annotated without first converting its syntax.
        if !old.is_regex
            || old.enabled
            || entry.enabled
            || old.source != entry.source
            || old.match_case != entry.match_case
        {
            reading_rules::validate_edit(&entry)?;
        }
        rows[index] = entry;
        index
    };
    reading_rules::validate(rows)?;
    Ok(index)
}

pub fn put(db: &str, entry: TextRule, revision: i64) -> Result<ReadingPreferences, String> {
    preferences(db, Some(revision), |conn| {
        let mut rows = rules_in(conn, None)?;
        if !book_exists(conn, entry.book_id)? {
            return Err(STALE.into());
        }
        let index = stage_edit(conn, &mut rows, entry)?;
        save(conn, &rows[index])
    })
}

/// One reviewed selection from a single rule list. Preserve the ordinal and
/// every field other than enabled, including disabled legacy expressions.
pub fn set_enabled(
    db: &str,
    ids: Vec<String>,
    enabled: bool,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    if ids.len() > MAX_RULES {
        return Err(FULL.into());
    }
    let mut pending = HashSet::with_capacity(ids.len());
    if ids.is_empty()
        || ids
            .iter()
            .any(|id| !reading_rules::valid_selected_id(id) || !pending.insert(id.as_str()))
    {
        return Err("rules.invalid".into());
    }
    preferences(db, Some(revision), |conn| {
        let mut rows = rules_in(conn, None)?;
        let mut scope = None;
        let mut changed = 0;
        for rule in &mut rows {
            if !pending.remove(rule.id.as_str()) {
                continue;
            }
            let key = (rule.kind, rule.book_id);
            if scope.is_some_and(|previous| previous != key) {
                return Err("rules.invalid".into());
            }
            scope = Some(key);
            if rule.enabled != enabled {
                rule.enabled = enabled;
                changed += 1;
            }
        }
        let (_, book) = scope.ok_or(STALE)?;
        if !pending.is_empty() || !book_exists(conn, book)? {
            return Err(STALE.into());
        }
        // Compiles every enabled expression individually and as a set.
        // Disabled legacy patterns can still be switched off safely.
        reading_rules::validate(&rows)?;
        if changed != 0 {
            let slots = vec!["?"; ids.len()].join(",");
            let sql = format!(
                "UPDATE reading_rules SET enabled=?1 WHERE enabled<>?1 AND id IN ({slots})"
            );
            let values = std::iter::once(&enabled as &dyn rusqlite::ToSql)
                .chain(ids.iter().map(|id| id as &dyn rusqlite::ToSql));
            if conn
                .execute(&sql, rusqlite::params_from_iter(values))
                .map_err(db_error)?
                != changed
            {
                return Err(STALE.into());
            }
        }
        Ok(())
    })
}

/// Preview an explicit local sample without reading chapter text, translation
/// credentials or provider settings. A draft never changes the saved revision.
pub fn preview_set(
    db: &str,
    text: &str,
    book_id: Option<u32>,
    glossary: bool,
    draft: Option<TextRule>,
    revision: i64,
) -> Result<String, String> {
    if text.len() > 8192 {
        return Err("rules.tooLong".into());
    }
    if book_id == Some(0)
        || draft
            .as_ref()
            .is_some_and(|rule| rule.book_id.is_some() && rule.book_id != book_id)
    {
        return Err("rules.invalid".into());
    }
    let mut rows = {
        let mut library = SqliteLibrary::open_existing(db).map_err(public_error)?;
        let tx = library.connection().transaction().map_err(|_| STORAGE)?;
        if revision_in(&tx)? != revision || !book_exists(&tx, book_id).map_err(public_error)? {
            return Err(STALE.into());
        }
        // Editing needs the full list for ID, duplicate and expression limits.
        // Without a draft, read only the globals and the chosen book.
        let scope = draft.is_none().then_some(book_id.unwrap_or(0));
        let mut rows = rules_in(&tx, scope).map_err(public_error)?;
        tx.commit().map_err(|_| STORAGE)?;
        if let Some(entry) = draft {
            stage_edit(library.connection(), &mut rows, entry).map_err(public_error)?;
        }
        rows
    };
    rows.retain(|rule| rule.book_id.is_none() || rule.book_id == book_id);
    reading_rules::preview_rules(&rows, book_id, text, glossary)
}

pub fn remove(db: &str, id: String, revision: i64) -> Result<ReadingPreferences, String> {
    preferences(db, Some(revision), |conn| {
        if conn
            .execute("DELETE FROM reading_rules WHERE id=?1", [id])
            .map_err(db_error)?
            != 1
        {
            return Err(STALE.into());
        }
        Ok(())
    })
}

pub fn move_entry(
    db: &str,
    id: String,
    direction: i32,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    preferences(db, Some(revision), |conn| {
        let mut rows = rules_in(conn, None)?;
        let index = rows.iter().position(|v| v.id == id).ok_or(STALE)?;
        reading_rules::move_rule(&mut rows, &id, direction)?;
        let other = &rows[index].id;
        if other != &id {
            let ordinal = |id: &str| {
                conn.query_row("SELECT ordinal FROM reading_rules WHERE id=?1", [id], |r| {
                    r.get::<_, i64>(0)
                })
                .map_err(db_error)
            };
            conn.execute("UPDATE reading_rules SET ordinal=CASE WHEN id=?1 THEN ?3 ELSE ?4 END WHERE id IN (?1,?2)",
                params![id,other,ordinal(other)?,ordinal(&id)?]).map_err(db_error)?;
        }
        Ok(())
    })
}

pub fn set_server(
    db: &str,
    server: Option<ReadingServer>,
    revision: i64,
) -> Result<ReadingPreferences, String> {
    preferences(db, Some(revision), |conn| {
        if let Some(value) = server {
            let server = validate_server(value)?;
            update_server(conn, &server)?;
            if server.uses_model() {
                conn.execute(
                    "INSERT INTO translation_model_choices(
                        provider,endpoint,model,context_tokens,paragraphs
                     ) VALUES(?1,?2,?3,?4,?5)
                     ON CONFLICT(provider) DO UPDATE SET
                        endpoint=excluded.endpoint,model=excluded.model,
                        context_tokens=excluded.context_tokens,paragraphs=excluded.paragraphs",
                    params![
                        server.provider,
                        server.endpoint,
                        server.model,
                        server.tuning.as_ref().map(|t| t.context_tokens),
                        server.tuning.as_ref().map(|t| t.paragraphs),
                    ],
                )
                .map_err(db_error)?;
            }
        } else {
            forget_servers(conn)?;
        }
        Ok(())
    })
}

pub fn reset(db: &str, revision: i64) -> Result<ReadingPreferences, String> {
    preferences(db, Some(revision), |conn| {
        conn.execute("DELETE FROM reading_rules", [])
            .map_err(db_error)?;
        forget_servers(conn)
    })
}

/// The restore owner has already remapped book IDs and holds a transaction.
/// Existing terms win regardless of their enabled state. A repeated restore
/// therefore cannot duplicate entries whose IDs collided on the first pass.
pub(crate) fn merge_in(
    conn: &Connection,
    entries: Vec<TextRule>,
    apply: bool,
) -> Result<(), String> {
    if entries.is_empty() {
        return Ok(());
    }
    reading_rules::validate(&entries)?;
    let mut local = rules_in(conn, None)?;
    let mut terms: HashSet<_> = local.iter().map(TextRule::key).collect();
    let mut ids: HashSet<_> = local.iter().map(|rule| rule.id.clone()).collect();
    let original = local.len();
    for mut row in entries {
        if !terms.insert(row.key()) {
            continue;
        }
        if terms.len() > MAX_RULES {
            return Err(FULL.into());
        }
        while !ids.insert(row.id.clone()) {
            row.id = next_id(conn)?;
        }
        local.push(row);
    }
    if original < local.len() {
        // Individually valid archives and local lists may exceed the
        // combined expression budget when merged.
        reading_rules::validate(&local)?;
        if apply {
            for row in &local[original..] {
                save(conn, row)?;
            }
            bump(conn, None)?;
        }
    }
    if apply {
        feature_preferences::mark_active(conn, FEATURE_KEY)?;
    }
    Ok(())
}

pub(crate) fn language(code: &str) -> bool {
    let (base, region) = code
        .split_once('-')
        .map_or((code, None), |(base, region)| (base, Some(region)));
    (2..=3).contains(&base.len())
        && base.bytes().all(|c| c.is_ascii_lowercase())
        && region.is_none_or(|tag| {
            (2..=8).contains(&tag.len()) && tag.bytes().all(|c| c.is_ascii_alphanumeric())
        })
}

/// Only provider roots and their known paths may be stored. Reject embedded
/// credentials, queries and alternate path spellings before URL normalization.
pub(crate) fn validate_server(mut server: ReadingServer) -> Result<ReadingServer, String> {
    // Bound allocations before normalizing strings supplied by a client.
    if server.endpoint.len() > 1536
        || server.model.len() > 384
        || server.prompt.len() > 1536
        || server.source.len() > 36
        || server.target.len() > 36
    {
        return Err(SERVER.into());
    }
    server.source = server.source.trim().to_ascii_lowercase();
    server.target = server.target.trim().to_ascii_lowercase();
    server.model = server.model.trim().to_owned();
    server.prompt = server.prompt.trim().to_owned();
    if (server.source != "auto" && !language(&server.source))
        || !language(&server.target)
        || server.source == server.target
        || (server.uses_model() && server.model.is_empty())
        || (server.requires_key()
            && (server.model.contains("..")
                || !server
                    .model
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._-:/@+".contains(&b))))
        || server.model.encode_utf16().count() > 128
        || server.prompt.encode_utf16().count() > 512
    {
        return Err(SERVER.into());
    }
    if let Some(tuning) = &server.tuning
        && (!matches!(tuning.context_tokens, 0 | 2048..=131_072)
            || tuning.paragraphs > 32
            || tuning.delay_ms > 60_000
            || !matches!(
                tuning.style.as_str(),
                "general" | "literary" | "creative" | "dialogue"
            )
            || !matches!(
                tuning.tone.as_str(),
                "neutral" | "formal" | "casual" | "humorous"
            ))
    {
        return Err(SERVER.into());
    }
    server.endpoint = if server.on_device() {
        let endpoint = if server.provider == "geminiNano" {
            "device://gemini-nano"
        } else {
            "device://mlkit"
        };
        if server.endpoint != endpoint
            || !server.model.is_empty()
            || !server.prompt.is_empty()
            || [&server.source, &server.target]
                .iter()
                .any(|tag| tag.len() != 2 || !tag.bytes().all(|b| b.is_ascii_lowercase()))
        {
            return Err(SERVER.into());
        }
        server.endpoint
    } else if server.provider == "huggingFace" {
        if [&server.source, &server.target]
            .iter()
            .any(|tag| tag.len() != 2 || !tag.bytes().all(|b| b.is_ascii_lowercase()))
        {
            return Err(SERVER.into());
        }
        let path = format!(
            "/models/Helsinki-NLP/opus-mt-{}-{}",
            server.source, server.target
        );
        super::service_http::trusted_endpoint(&server.endpoint, &path).map_err(|_| SERVER)?
    } else {
        provider_endpoint(&server.endpoint, &server.provider, &server.model)?
    };
    Ok(server)
}

fn provider_endpoint(address: &str, provider: &str, model: &str) -> Result<String, String> {
    let gemini_path;
    let fixed = match provider {
        "openAi" => Some(("https://api.openai.com", "/v1/chat/completions")),
        "openRouter" => Some(("https://openrouter.ai", "/api/v1/chat/completions")),
        "deepSeek" => Some(("https://api.deepseek.com", "/v1/chat/completions")),
        "nvidia" => Some(("https://integrate.api.nvidia.com", "/v1/chat/completions")),
        "claude" => Some(("https://api.anthropic.com", "/v1/messages")),
        "googleTranslate" => Some(("https://translate.googleapis.com", "/translate_a/single")),
        "gemini" => {
            if model.is_empty()
                || model.len() > 128
                || model.contains("..")
                || !model
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
            {
                return Err(SERVER.into());
            }
            gemini_path = format!("/v1beta/models/{model}:generateContent");
            Some((
                "https://generativelanguage.googleapis.com",
                gemini_path.as_str(),
            ))
        }
        _ => None,
    };
    if let Some((origin, path)) = fixed {
        let expected = format!("{origin}{path}");
        let trimmed = address.trim();
        let trimmed_no_slash = trimmed.strip_suffix('/').unwrap_or(trimmed);
        if trimmed_no_slash != expected && trimmed_no_slash != origin {
            return Err(SERVER.into());
        }
        return Ok(expected);
    }
    if provider == "ollama"
        && let Some(local) = super::service_http::lan_ollama(address.trim(), "/api/chat")
    {
        return Ok(local);
    }
    if provider == "openAiCompatible" {
        return super::service_http::trusted_openai_endpoint(address).map_err(|_| SERVER.into());
    }
    if provider == "deepL" {
        let trimmed = address.trim();
        if let Some(base) = trimmed
            .strip_suffix("/v2/")
            .or_else(|| trimmed.strip_suffix("/v2"))
        {
            return super::service_http::trusted_endpoint(base, "/v2/translate")
                .map_err(|_| SERVER.into());
        }
    }
    let path = match provider {
        "libreTranslate" => "/translate",
        "ollama" => "/api/chat",
        "deepL" => "/v2/translate",
        _ => return Err(SERVER.into()),
    };
    super::service_http::trusted_endpoint(address, path).map_err(|_| SERVER.into())
}

#[derive(Deserialize)]
struct LegacySettings<'a> {
    version: u32,
    #[serde(borrow)]
    rules: Option<&'a RawValue>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct LegacyServer {
    #[serde(rename = "version")]
    _version: serde::de::IgnoredAny,
    #[serde(rename = "rules")]
    _rules: Option<serde::de::IgnoredAny>,
    endpoint: Option<String>,
    source: Option<String>,
    target: Option<String>,
    provider: Option<String>,
    model: Option<String>,
    prompt: Option<String>,
}

fn legacy_server(raw: &str) -> Result<Option<ReadingServer>, String> {
    let config: LegacyServer = serde_json::from_str(raw).map_err(|_| SERVER)?;
    let Some(endpoint) = config.endpoint else {
        return Ok(None);
    };
    validate_server(ReadingServer {
        endpoint,
        source: config.source.ok_or(SERVER)?,
        target: config.target.ok_or(SERVER)?,
        provider: config.provider.unwrap_or_else(|| "libreTranslate".into()),
        model: config.model.unwrap_or_default(),
        prompt: config.prompt.unwrap_or_default(),
        tuning: None,
    })
    .map(Some)
}

/// Do not discard a prompt or model just because it failed validation.
/// Only keep the original provider metadata when the envelope is known
/// and any endpoint is safe. Other settings fields may contain credentials.
pub(super) fn recovery_json(json: &str) -> std::borrow::Cow<'_, str> {
    #[derive(Deserialize, serde::Serialize)]
    struct Recovered<'a> {
        #[serde(borrow)]
        version: Option<&'a RawValue>,
        #[serde(borrow)]
        rules: Option<&'a RawValue>,
    }
    if json.len() <= super::kv::MAX_LEGACY_BYTES
        && let Ok(raw) = serde_json::from_str::<String>(json)
        && !serde_json::from_str::<LegacyServer>(&raw).is_ok_and(|config| {
            config.endpoint.is_none_or(|address| {
                provider_endpoint(
                    &address,
                    config.provider.as_deref().unwrap_or("libreTranslate"),
                    config.model.as_deref().unwrap_or_default(),
                )
                .is_ok()
            })
        })
        && let Ok(rows) = serde_json::from_str::<Recovered>(&raw)
        && let Ok(safe) = serde_json::to_string(&rows).and_then(|s| serde_json::to_string(&s))
    {
        return std::borrow::Cow::Owned(safe);
    }
    std::borrow::Cow::Borrowed(json)
}

/// Read the old one-million-UTF-16-unit setting one row at a time, so
/// malformed entries never suppress healthy siblings.
pub(super) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    if raw.len() > 3_000_000 || raw.encode_utf16().count() > 1_000_000 {
        return Ok(false);
    }
    let Ok(LegacySettings { version: 1, rules }) = serde_json::from_str(raw) else {
        return Ok(false);
    };
    let (rows, mut complete) = match rules.and_then(|raw| {
        serde_json::Deserializer::from_str(raw.get())
            .deserialize_seq(feature_preferences::LegacyRows)
            .ok()
    }) {
        Some(rows) => (rows, true),
        None => (Vec::new(), false),
    };
    let mut existing = rules_in(conn, None)?;
    let mut terms: HashSet<_> = existing.iter().map(TextRule::key).collect();
    let mut ids: HashSet<_> = existing.iter().map(|row| row.id.clone()).collect();
    let original = existing.len();
    for raw_row in rows {
        // Legacy UTF-16 fields can use up to six bytes per JSON escape.
        if ids.len() >= MAX_RULES || raw_row.get().len() > 10 * 1024 {
            complete = false;
            continue;
        }
        let Ok(mut row) = serde_json::from_str::<TextRule>(raw_row.get()) else {
            complete = false;
            continue;
        };
        let enabled = row.enabled;
        if reading_rules::sanitize_legacy(&mut row).is_err()
            || !book_exists(conn, row.book_id)?
            || ids.contains(&row.id)
            || !terms.insert(row.key())
        {
            complete = false;
            continue;
        }
        complete &= row.enabled == enabled;
        ids.insert(row.id.clone());
        existing.push(row);
    }
    let mut changed = existing.len() > original;
    if changed {
        if reading_rules::validate(&existing).is_err() {
            // Stay within the combined expression budget. Never modify
            // previously stored filters or discard the original patterns.
            for row in &mut existing[original..] {
                if row.is_regex {
                    row.enabled = false;
                }
            }
            complete = false;
            reading_rules::validate(&existing)?;
        }
        for row in &existing[original..] {
            save(conn, row)?;
        }
    }
    match legacy_server(raw) {
        Ok(Some(server)) if server_in(conn)?.is_none() => {
            update_server(conn, &server)?;
            changed = true;
        }
        Ok(None) => {}
        _ => complete = false,
    }
    if changed {
        bump(conn, None)?;
    }
    Ok(complete)
}
