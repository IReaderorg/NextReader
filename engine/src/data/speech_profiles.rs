//! Device-local speech profiles. Each operation returns the selected id,
//! validated rows and revision from one SQLite snapshot.
mod legacy;
pub(super) use legacy::{import_active, import_legacy, recovery_json};

use super::{feature_preferences, speech_service, sqlite::SqliteLibrary};
use crate::domain::{
    speech_profiles::{SpeechProfile, SpeechProfiles},
    speech_service::{SpeechProvider, SpeechServer},
};
use rusqlite::{Connection, TransactionBehavior, params};

pub(super) const PROFILES: &str = "audioStudioProfiles.v1";
pub(super) const ACTIVE: &str = "audioStudioActive.v1";
const MAX_PROFILES: usize = 128;
const STORAGE: &str = "speech.storage";
const STALE: &str = "speech.stale";
const NAME: &str = "speech.name";

fn valid_id(id: &str) -> bool {
    (1..=128).contains(&id.len())
        && id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'-' | b'_'))
}

fn validate(profile: SpeechProfile) -> Result<SpeechProfile, String> {
    let name = profile.name.trim();
    if name.is_empty()
        || name.len() > 384
        || name.encode_utf16().count() > 128
        || name.chars().any(char::is_control)
    {
        return Err(NAME.into());
    }
    Ok(SpeechProfile {
        id: profile.id,
        name: name.to_owned(),
        server: speech_service::validate(profile.server)?,
    })
}

fn kind(kind: SpeechProvider) -> &'static str {
    match kind {
        SpeechProvider::Coqui => "coqui",
        SpeechProvider::Piper => "piper",
        SpeechProvider::Openai => "openai",
        SpeechProvider::Gradio => "gradio",
    }
}

fn store(conn: &Connection, profile: &SpeechProfile, create: bool) -> Result<bool, String> {
    let query = if create {
        "INSERT INTO speech_profiles(id,name,kind,address,speaker,language,model,speed,api_name,parameters,output_index,legacy)
         VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12) ON CONFLICT(id) DO NOTHING"
    } else {
        "UPDATE speech_profiles SET name=?2,kind=?3,address=?4,speaker=?5,language=?6,model=?7,
         speed=?8,api_name=?9,parameters=?10,output_index=?11,legacy=?12 WHERE id=?1"
    };
    let server = &profile.server;
    conn.prepare_cached(query)
        .map_err(|_| STORAGE)?
        .execute(params![
            profile.id,
            profile.name,
            kind(server.kind),
            server.address,
            server.speaker,
            server.language,
            server.model,
            server.speed,
            server.api_name,
            server.parameters,
            server.output_index,
            server.legacy,
        ])
        .map(|n| n == 1)
        .map_err(|_| STORAGE.into())
}

fn row(row: &rusqlite::Row<'_>) -> rusqlite::Result<SpeechProfile> {
    let kind = match row.get::<_, String>(2)?.as_str() {
        "coqui" => SpeechProvider::Coqui,
        "gradio" => SpeechProvider::Gradio,
        "piper" => SpeechProvider::Piper,
        "openai" => SpeechProvider::Openai,
        _ => return Err(rusqlite::Error::InvalidQuery),
    };
    Ok(SpeechProfile {
        id: row.get(0)?,
        name: row.get(1)?,
        server: SpeechServer {
            kind,
            address: row.get(3)?,
            speaker: row.get(4)?,
            language: row.get(5)?,
            model: row.get(6)?,
            speed: row.get(7)?,
            api_name: row.get(8)?,
            parameters: row.get(9)?,
            output_index: row.get(10)?,
            legacy: row.get(11)?,
        },
    })
}

fn snapshot(conn: &Connection) -> Result<SpeechProfiles, String> {
    let (active_id,revision)=conn.query_row(
        "SELECT a.id,b.revision FROM speech_profile_settings b LEFT JOIN speech_profiles a ON a.id=b.selected WHERE b.singleton=1",[],
        |r|Ok((r.get(0)?,r.get(1)?))).map_err(|_|STORAGE)?;
    let mut statement=conn.prepare_cached(
        "SELECT id,name,kind,address,speaker,language,model,speed,api_name,parameters,output_index,legacy
         FROM speech_profiles ORDER BY rowid LIMIT ?1").map_err(|_|STORAGE)?;
    let rows = statement
        .query_map([(MAX_PROFILES + 1) as u32], row)
        .map_err(|_| STORAGE)?;
    let mut items = Vec::new();
    for row in rows {
        if items.len() >= MAX_PROFILES {
            return Err("speech.tooLarge".into());
        }
        let entry = row.map_err(|_| STORAGE)?;
        if !valid_id(&entry.id) {
            return Err(STORAGE.into());
        }
        items.push(validate(entry).map_err(|_| STORAGE)?);
    }
    Ok(SpeechProfiles {
        active_id,
        revision,
        items,
    })
}

fn profiles(
    db: &str,
    expected: Option<i64>,
    change: impl FnOnce(&Connection) -> Result<(), String>,
) -> Result<SpeechProfiles, String> {
    let mut library = SqliteLibrary::open(db).map_err(|_| STORAGE)?;
    let behavior = if expected.is_some() {
        TransactionBehavior::Immediate
    } else {
        TransactionBehavior::Deferred
    };
    let tx = library
        .connection()
        .transaction_with_behavior(behavior)
        .map_err(|_| STORAGE)?;
    if let Some(revision) = expected {
        if tx.execute("UPDATE speech_profile_settings SET revision=revision+1 WHERE singleton=1 AND revision=?1",[revision]).map_err(|_|STORAGE)?!=1 {
            return Err(STALE.into());
        }
        change(&tx)?;
        for key in [PROFILES, ACTIVE] {
            feature_preferences::mark_active(&tx, key).map_err(|_| STORAGE)?;
        }
    }
    let result = snapshot(&tx)?;
    tx.commit().map_err(|_| STORAGE)?;
    Ok(result)
}

pub fn load(db: &str) -> Result<SpeechProfiles, String> {
    profiles(db, None, |_| Ok(()))
}

pub fn save(db: &str, profile: SpeechProfile, expected: i64) -> Result<SpeechProfiles, String> {
    let mut profile = validate(profile)?;
    profiles(db, Some(expected), |conn| {
        let create = profile.id.is_empty();
        if create {
            profile.id = conn
                .query_row("SELECT lower(hex(randomblob(16)))", [], |row| row.get(0))
                .map_err(|_| STORAGE)?;
        }
        if !valid_id(&profile.id) || !store(conn, &profile, create)? {
            return Err(STALE.into());
        }
        Ok(())
    })
}

pub fn select(db: &str, id: Option<String>, expected: i64) -> Result<SpeechProfiles, String> {
    profiles(db, Some(expected), |conn| {
        if conn
            .execute(
                "UPDATE speech_profile_settings SET selected=?1 WHERE singleton=1 AND
            (?1 IS NULL OR EXISTS (SELECT 1 FROM speech_profiles WHERE id=?1))",
                [id.as_deref()],
            )
            .map_err(|_| STORAGE)?
            != 1
        {
            return Err(STALE.into());
        }
        Ok(())
    })
}

pub fn delete(db: &str, id: &str, expected: i64) -> Result<SpeechProfiles, String> {
    profiles(db, Some(expected), |conn| {
        if !valid_id(id)
            || conn
                .execute("DELETE FROM speech_profiles WHERE id=?1", [id])
                .map_err(|_| STORAGE)?
                != 1
        {
            return Err(STALE.into());
        }
        Ok(())
    })
}
