//! Profile-specific states. Capture identities through the production adapters
//! and inject only the synthetic checkpoint, interruption or remote observation.
use super::{EPOCH, Error, Preset, Recipe};
use crate::{
    data::{
        cloud_sync, feature_preferences, kv, reading_rules, speech_profiles, sync_config,
        translations,
    },
    domain::{
        reading_rules::{RuleKind, TermType, TextRule},
        translations::{TranslationRecord, source_hash},
    },
};
use rusqlite::{Connection, TransactionBehavior, params};

pub(super) fn prepare(conn: &Connection, recipe: Recipe) -> Result<(), Error> {
    match recipe.preset {
        Preset::Rtl => preference(conn, "flutter.languageTag", "String", r#""fa""#)?,
        Preset::Accessibility => preference(conn, "flutter.size", "Double", "32.0")?,
        Preset::Translation => translated(conn)?,
        Preset::Speech => voice(conn)?,
        Preset::Downloads => {
            // Previous process ownership must be read back as paused, never
            // resumed without an explicit request. Preserve a second retry.
            conn.execute_batch(
                "INSERT INTO download_jobs(book_id,link_revision,generation,owner,completed,state,failure)
                 VALUES(1,0,'checkpoint-a','previous-session',1,'queued',NULL),
                       (11,0,'checkpoint-b',NULL,0,'failed','network');
                 INSERT INTO download_pending(book_id,ordinal)
                 SELECT book_id,ordinal FROM chapters WHERE available=0 ORDER BY book_id;",
            )?;
        }
        Preset::Offline | Preset::Conflicts => {
            conn.execute(
                "INSERT INTO cloud_devices(id,name,platform,fingerprint,added_at,last_active_at,is_current,revoked)
                 VALUES('synthetic','Offline','fixture','fixture_1',?1,?1,1,0)",
                [EPOCH * 1_000],
            )?;
            conn.execute(
                "UPDATE books SET chapter=0,progress=0.25,last_read=?1 WHERE id=2",
                [EPOCH],
            )?;
        }
        _ => {}
    }
    Ok(())
}

fn preference(conn: &Connection, key: &str, kind: &str, json: &str) -> Result<(), Error> {
    kv::validate_entry(kind, json).map_err(|_| Error::Contract)?;
    conn.execute(
        "INSERT INTO app_kv(key,value_type,value_json,updated_at) VALUES(?1,?2,?3,?4)",
        params![key, kind, json, EPOCH],
    )?;
    Ok(())
}

fn translated(conn: &Connection) -> Result<(), Error> {
    // Bind exactly the same chapter text (including seed) as a normal save.
    let (title, body): (String, String) = conn.query_row(
        "SELECT title,body FROM chapters WHERE book_id=2 AND ordinal=0",
        [],
        |row| Ok((row.get(0)?, row.get(1)?)),
    )?;
    let translation = TranslationRecord {
        book_id: 2,
        chapter_index: 0,
        title,
        source_lang: "en".into(),
        target_lang: "fa".into(),
        source_hash: source_hash(&body),
        text: "قایق به بندر رسید.\n\nچراغ ساحل.".into(),
        updated_at_ms: EPOCH * 1_000,
    };
    translations::upsert_if_newer(conn, &translation).map_err(|_| Error::Contract)?;
    let rule = TextRule {
        id: "fixture_harbor".into(),
        kind: RuleKind::Glossary,
        source: "harbor".into(),
        target: "بندر".into(),
        enabled: true,
        match_case: false,
        is_regex: false,
        book_id: None,
        term_type: TermType::Place,
        note: String::new(),
    };
    reading_rules::merge_in(conn, vec![rule], true).map_err(|_| Error::Contract)
}

fn voice(conn: &Connection) -> Result<(), Error> {
    // The existing importer validates settings and preserves a deterministic
    // profile ID. This is a reserved non-resolving host, never a real service.
    let profile = r#"[{"id":"fixture_voice","name":"Harbor","kind":"coqui",
                      "address":"https://voice.invalid","speaker":"reader","language":"en"}]"#;
    if !speech_profiles::import_legacy(conn, profile).map_err(|_| Error::Contract)?
        || !speech_profiles::import_active(conn, "fixture_voice").map_err(|_| Error::Contract)?
    {
        return Err(Error::Contract);
    }
    for key in [speech_profiles::PROFILES, speech_profiles::ACTIVE] {
        feature_preferences::mark_active(conn, key).map_err(|_| Error::Storage)?;
    }
    Ok(())
}

pub(super) fn sync_checkpoint(db: &str, preset: Preset) -> Result<(), Error> {
    // Resolve only within the synthetic guest's project. The offline preset
    // stays unbound so it cannot upload a selection from a later account.
    if preset == Preset::Conflicts {
        let config = sync_config::load(db, None).map_err(|_| Error::Contract)?;
        sync_config::project(
            db,
            config.revision,
            "https://conflict.example.org".into(),
            Some("fixture-public-key".into()),
        )
        .map_err(|_| Error::Contract)?;
    }
    let state = cloud_sync::enqueue_snapshot(db, 0).map_err(|_| Error::Contract)?;
    if state.queue.len() != 1 {
        return Err(Error::Contract);
    }
    cloud_sync::transaction(db, TransactionBehavior::Immediate, |conn| {
        let checkpoint = if preset == Preset::Offline {
            "UPDATE cloud_changes SET id='fixture_change',scope=zeroblob(32),
             attempts=1,failure='network' WHERE book_id=2"
        } else {
            "UPDATE cloud_changes SET id='fixture_change',
             remote_summary=local_summary,remote_chapter=local_chapter,
             remote_updated=local_updated+1000,remote_progress=0.75 WHERE book_id=2"
        };
        conn.execute(checkpoint, []).map_err(|_| "cloud.storage")?;
        conn.execute("UPDATE cloud_state SET revision=revision+1", [])
            .map_err(|_| "cloud.storage")?;
        Ok(())
    })
    .map_err(|_| Error::Storage)
}
