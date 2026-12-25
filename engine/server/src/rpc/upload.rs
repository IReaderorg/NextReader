//! Browser uploads are a bounded JSON transport. Decode each payload into
//! an anonymous handle. The supplied name is document metadata only.
use super::{
    BASE64, ServerState, collection_lock, encode, invalid, lock, transfer::archive_error, value,
};
use base64::read::DecoderReader;
use nextreader_engine::data::{
    backup, legacy, local, ownership,
    restore::{self, PreparedRestore},
};
use serde_json::{Map, Value};
use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Seek},
    path::Path,
};

const BAD_DATA: &str = "parameter 'data' is not valid base64";
const LIMIT: &str = "transfer.limit";
const STORAGE: &str = "transfer.storage";

fn name<'a>(params: &'a Map<String, Value>, fallback: &'static str) -> Result<&'a Path, String> {
    let value = match params.get("name") {
        None | Some(Value::Null) => fallback,
        Some(Value::String(s)) if s.len() <= 4096 => s,
        _ => return Err(invalid("name")),
    };
    let base = value
        .rsplit(['/', '\\'])
        .next()
        .ok_or_else(|| invalid("name"))?;
    if base.is_empty() || base.chars().any(char::is_control) {
        return Err(invalid("name"));
    }
    Ok(Path::new(base))
}

fn decode(data: &str, limit: u64) -> Result<File, String> {
    // Check the encoded bound first, then enforce the exact decoded bound.
    // The final four base64 characters can represent 1, 2 or 3 bytes.
    let max = usize::try_from(limit)
        .ok()
        .and_then(|n| base64::encoded_len(n, true))
        .ok_or(LIMIT)?;
    if data.len() > max {
        return Err(LIMIT.into());
    }
    if data.is_empty() || !data.len().is_multiple_of(4) {
        return Err(BAD_DATA.into());
    }
    let mut file = tempfile::tempfile().map_err(|_| STORAGE)?;
    let mut source = DecoderReader::new(data.as_bytes(), &BASE64).take(limit + 1);
    let bytes = io::copy(&mut source, &mut file).map_err(|error| match error.kind() {
        io::ErrorKind::InvalidData | io::ErrorKind::UnexpectedEof => BAD_DATA,
        _ => STORAGE,
    })?;
    if bytes > limit {
        return Err(LIMIT.into());
    }
    file.rewind().map_err(|_| STORAGE)?;
    Ok(file)
}

fn payload(params: &Map<String, Value>, limit: u64) -> Result<File, String> {
    let text = value(params, "data")?
        .as_str()
        .ok_or_else(|| invalid("data"))?;
    decode(text, limit)
}

pub(super) fn import(state: &ServerState, params: &Map<String, Value>) -> Result<Value, String> {
    let path = name(params, "book.epub")?;
    let extension = path
        .extension()
        .and_then(|ext| ext.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    let file = payload(params, local::import_limit(&extension)?)?;
    let book = local::load_import_file(file, path)?;
    let _guard = lock(&state.db_lock);
    encode(local::save_import(&state.db_path(), book).map_err(archive_error)?)
}

/// A browser upload never supplies a path on the server.
pub(super) fn clear_books(
    state: &ServerState,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    if restore::legacy_path(name(params, "backup.nrb")?) {
        return Err("libraryClear.backup".into());
    }
    let preview = super::opt_string(params, "previewId")?;
    let file = payload(params, backup::MAX_FILE as u64).map_err(|error| {
        if error == LIMIT {
            "libraryClear.limit"
        } else {
            "libraryClear.backup"
        }
    })?;
    let _guard = collection_lock(state)?;
    encode(backup::clear_books(
        &state.db_path(),
        file,
        preview.as_deref(),
    )?)
}

pub(super) enum RestoreMode<'a> {
    Legacy(bool),
    Preview,
    Checked(&'a str),
    RecoveryPreview,
    RecoveryChecked(&'a str),
}

impl<'a> RestoreMode<'a> {
    fn preview_id(params: &'a Map<String, Value>) -> Result<&'a str, String> {
        let id = params
            .get("previewId")
            .and_then(Value::as_str)
            .ok_or("restore.invalid")?;
        restore::validate_preview_id(id)?;
        Ok(id)
    }

    pub(super) fn checked(params: &'a Map<String, Value>) -> Result<Self, String> {
        Ok(Self::Checked(Self::preview_id(params)?))
    }

    pub(super) fn recovery_checked(params: &'a Map<String, Value>) -> Result<Self, String> {
        Ok(Self::RecoveryChecked(Self::preview_id(params)?))
    }

    fn validate_format(&self, legacy: bool) -> Result<(), String> {
        if !legacy && matches!(self, Self::RecoveryPreview | Self::RecoveryChecked(_)) {
            return Err("restore.invalid".into());
        }
        Ok(())
    }

    fn upload_error(&self, error: String) -> String {
        match self {
            Self::Legacy(_) => error,
            _ if error == LIMIT => "restore.limit".into(),
            _ => restore::checked_error(error),
        }
    }
}

pub(super) fn restore_path(
    state: &ServerState,
    path: &Path,
    mode: RestoreMode<'_>,
) -> Result<Value, String> {
    let old = restore::legacy_path(path);
    mode.validate_format(old)?;
    let file = ownership::open_guarded(path, OpenOptions::new().read(true)).map_err(|_| STORAGE)?;
    restore(state, file, old, mode)
}

pub(super) fn restore_upload(
    state: &ServerState,
    params: &Map<String, Value>,
    mode: RestoreMode<'_>,
) -> Result<Value, String> {
    let path = name(params, "backup.nrb").map_err(|error| mode.upload_error(error))?;
    let old = restore::legacy_path(path);
    mode.validate_format(old)?;
    let limit = if old {
        legacy::MAX_FILE_BYTES
    } else {
        backup::MAX_FILE
    };
    let file = payload(params, limit as u64).map_err(|error| mode.upload_error(error))?;
    restore(state, file, old, mode)
}

pub(super) fn restore(
    state: &ServerState,
    file: File,
    old: bool,
    mode: RestoreMode<'_>,
) -> Result<Value, String> {
    let db = state.db_path();
    let input = PreparedRestore::read(file, old);
    match mode {
        RestoreMode::Legacy(false) => {
            let archive = input?;
            let _guard = lock(&state.db_lock);
            encode(archive.merge(&db, false).map_err(archive_error)?)
        }
        RestoreMode::Legacy(true) => {
            let approved = input?.replan(&db).map_err(archive_error)?;
            let _guard = collection_lock(state)?;
            encode(approved.apply().map_err(archive_error)?)
        }
        RestoreMode::Preview => {
            let archive = input.map_err(restore::checked_error)?;
            let _guard = lock(&state.db_lock);
            encode(archive.preview(&db).map_err(restore::checked_error)?)
        }
        RestoreMode::Checked(id) => {
            // Migrating a preferences file writes to the collection. Verify
            // the prepared input before that step and again in the merge.
            let approved = input
                .and_then(|archive| archive.confirm(&db, id))
                .map_err(restore::checked_error)?;
            let _guard = collection_lock(state)?;
            encode(approved.apply().map_err(restore::checked_error)?)
        }
        RestoreMode::RecoveryPreview => {
            let archive = input.map_err(restore::checked_error)?;
            let _guard = lock(&state.db_lock);
            encode(
                archive
                    .preview_missing(&db)
                    .map_err(restore::checked_error)?,
            )
        }
        RestoreMode::RecoveryChecked(id) => {
            let approved = input
                .and_then(|archive| archive.confirm_missing(&db, id))
                .map_err(restore::checked_error)?;
            // Text-only recovery must never create a library or migrate preferences.
            let _guard = lock(&state.db_lock);
            encode(approved.apply().map_err(restore::checked_error)?)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use base64::Engine as _;

    #[test]
    fn checked_backup_uploads_distinguish_malformed_data_from_oversize() {
        let large = decode(&BASE64.encode([1, 2, 3]), 2).expect_err("over budget");
        let malformed = decode("###=", 2).expect_err("malformed");
        for mode in [
            RestoreMode::Preview,
            RestoreMode::Checked("review"),
            RestoreMode::RecoveryPreview,
            RestoreMode::RecoveryChecked("review"),
        ] {
            assert_eq!(mode.upload_error(large.clone()), "restore.limit");
            assert_eq!(mode.upload_error(malformed.clone()), "restore.invalid");
            assert_eq!(mode.upload_error(STORAGE.into()), STORAGE);
        }
        assert_eq!(RestoreMode::Legacy(false).upload_error(large), LIMIT);
        assert_eq!(RestoreMode::Legacy(true).upload_error(malformed), BAD_DATA);
    }

    #[test]
    fn padded_last_block_and_invalid_suffix_cannot_bypass_limits() {
        for limit in [1, 2, 3, 101, 8192, 32767] {
            let input = vec![42u8; limit];
            let encoded = BASE64.encode(&input);
            let mut file = decode(&encoded, limit as u64).expect("exact limit");
            let mut actual = Vec::new();
            file.read_to_end(&mut actual).expect("rewound");
            assert_eq!(actual, input);
            let too_much = BASE64.encode(vec![42u8; limit + 1]);
            assert_eq!(
                decode(&too_much, limit as u64).expect_err("oversize"),
                LIMIT
            );
        }
        let malformed = format!("{}####", BASE64.encode(vec![0u8; 12288]));
        assert_eq!(
            decode(&malformed, 32768).expect_err("malformed suffix"),
            BAD_DATA
        );
    }
}
