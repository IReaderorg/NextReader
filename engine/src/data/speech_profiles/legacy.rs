//! Import old Audio Studio preferences once. Good rows survive a malformed
//! sibling. A recovery record never contains an invalid URL or unused fields.
use super::{
    Connection, MAX_PROFILES, STORAGE, SpeechProfile, SpeechProvider, SpeechServer, store,
    valid_id, validate,
};
use crate::data::feature_preferences::LegacyRows;
use serde::{Deserialize, Deserializer};
use serde_json::value::RawValue;
use std::borrow::Cow;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Old {
    id: String,
    name: String,
    kind: SpeechProvider,
    address: String,
    speaker: Option<String>,
    language: Option<String>,
    model: Option<String>,
    speed: Option<f64>,
    api_name: Option<String>,
    parameters: Option<String>,
    output_index: Option<i32>,
    legacy: Option<bool>,
}

fn read(raw: &RawValue) -> Option<SpeechProfile> {
    if raw.get().len() > 32 * 1024 {
        return None;
    }
    let v: Old = serde_json::from_str(raw.get()).ok()?;
    if !valid_id(&v.id) {
        return None;
    }
    validate(SpeechProfile {
        id: v.id,
        name: v.name,
        server: SpeechServer {
            kind: v.kind,
            address: v.address,
            speaker: v.speaker.unwrap_or_default(),
            language: v.language.unwrap_or_default(),
            model: v.model.unwrap_or_default(),
            speed: v.speed.unwrap_or(1.0),
            api_name: v.api_name.unwrap_or_default(),
            parameters: v.parameters.unwrap_or_else(|| r#"["{text}"]"#.into()),
            output_index: v.output_index.unwrap_or_default(),
            legacy: v.legacy.unwrap_or_default(),
        },
    })
    .ok()
}

fn rows(raw: &str) -> Option<Vec<&RawValue>> {
    let mut decoder = serde_json::Deserializer::from_str(raw);
    let list = (&mut decoder).deserialize_seq(LegacyRows).ok()?;
    decoder.end().ok()?;
    Some(list)
}

pub(in crate::data) fn import_legacy(conn: &Connection, raw: &str) -> Result<bool, String> {
    let Some(rows) = rows(raw) else {
        return Ok(false);
    };
    let mut count = conn
        .query_row("SELECT count(*) FROM speech_profiles", [], |row| {
            row.get::<_, u32>(0)
        })
        .map_err(|_| STORAGE)? as usize;
    let mut complete = true;
    let before = count;
    for row in rows {
        if count >= MAX_PROFILES {
            complete = false;
            break;
        }
        let Some(profile) = read(row) else {
            complete = false;
            continue;
        };
        if store(conn, &profile, true)? {
            count += 1;
        } else {
            complete = false;
        }
    }
    if before != count {
        conn.execute(
            "UPDATE speech_profile_settings SET revision=revision+1 WHERE singleton=1",
            [],
        )
        .map_err(|_| STORAGE)?;
    }
    Ok(complete)
}

pub(in crate::data) fn import_active(conn: &Connection, id: &str) -> Result<bool, String> {
    if id.is_empty() {
        return Ok(true);
    }
    if !valid_id(id) {
        return Ok(false);
    }
    conn.execute(
        "UPDATE speech_profile_settings SET revision=revision+1, selected=?1 WHERE singleton=1 AND selected IS NULL",
        [id]
    ).map(|n|n==1).map_err(|_|STORAGE.into())
}

pub(in crate::data) fn recovery_json(json: &str) -> Cow<'_, str> {
    let recovered = serde_json::from_str::<String>(json)
        .ok()
        .and_then(|raw| {
            let valid = rows(&raw)?.into_iter().filter_map(read).collect::<Vec<_>>();
            serde_json::to_string(&valid).ok()
        })
        .and_then(|raw| serde_json::to_string(&raw).ok());
    recovered
        .map(Cow::Owned)
        .unwrap_or_else(|| Cow::Borrowed("\"[]\""))
}
