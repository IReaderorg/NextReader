//! Stage browser documents in anonymous handles before acquiring a library
//! lock. The supplied name is metadata only, never a path on the server.
use super::{
    BASE64, ServerState, collection_lock, encode, invalid, lock, transfer::archive_error, value,
};
use base64::{Engine as _, read::DecoderReader};
use omnira_engine::data::{
    backup, legacy, local, ownership,
    restore::{self, PreparedRestore},
};
use serde_json::{Map, Value};
use std::{
    fs::{File, OpenOptions},
    io::{self, Read, Seek, Write},
    path::Path,
};

const BAD_DATA: &str = "parameter 'data' is not valid base64";
const INVALID: &str = "transfer.invalid";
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
    stage(DecoderReader::new(data.as_bytes(), &BASE64), limit, None)
}

fn stage(source: impl Read, limit: u64, length: Option<u64>) -> Result<File, String> {
    let bound = length.unwrap_or(limit);
    if bound > limit {
        return Err(LIMIT.into());
    }
    if length == Some(0) {
        return Err(INVALID.into());
    }
    // Both readers end at the document boundary. Allow one extra byte to
    // detect an overlong frame or an oversized final block of base64.
    let mut source = source.take(bound + 1);
    let mut file = tempfile::tempfile().map_err(|_| STORAGE)?;
    let mut bytes = 0u64;
    let mut chunk = vec![0; 64 * 1024];
    loop {
        let read =
            source
                .read(&mut chunk)
                .map_err(|error| match error.kind() {
                    io::ErrorKind::InvalidData | io::ErrorKind::UnexpectedEof => {
                        if length.is_some() { INVALID } else { BAD_DATA }
                    }
                    io::ErrorKind::ConnectionAborted | io::ErrorKind::ConnectionReset
                        if length.is_some() =>
                    {
                        INVALID
                    }
                    _ => STORAGE,
                })?;
        if read == 0 {
            break;
        }
        bytes += read as u64;
        if let Some(length) = length {
            restore::job::upload(bytes, length)?;
        }
        file.write_all(&chunk[..read]).map_err(|_| STORAGE)?;
    }
    if bytes > limit {
        return Err(LIMIT.into());
    }
    if length.is_some_and(|expected| bytes != expected) {
        return Err(INVALID.into());
    }
    file.rewind().map_err(|_| STORAGE)?;
    Ok(file)
}

pub(super) enum Document<'a> {
    Import,
    Restore(RestoreMode<'a>),
    ClearBooks,
}

impl<'a> Document<'a> {
    // This is the complete allowlist for framed documents. Legacy apply is
    // constructed only by the existing JSON route, outside this parser.
    pub(super) fn parse(
        method: &str,
        params: &'a Map<String, Value>,
    ) -> Result<Option<Self>, String> {
        Ok(Some(match method {
            "import_upload" => Self::Import,
            "restore_backup_preview_upload" => Self::Restore(RestoreMode::Preview),
            "restore_backup_checked_upload" => Self::Restore(RestoreMode::checked(params)?),
            "recover_legacy_preview_upload" => {
                Self::Restore(RestoreMode::recovery_preview(params)?)
            }
            "recover_legacy_checked_upload" => {
                Self::Restore(RestoreMode::recovery_checked(params)?)
            }
            "recover_legacy_selected_upload" => {
                Self::Restore(RestoreMode::recovery_selected(params)?)
            }
            "recover_portable_options_upload" => {
                Self::Restore(RestoreMode::portable(params, "name", false)?)
            }
            "recover_portable_selected_upload" => {
                Self::Restore(RestoreMode::portable(params, "name", true)?)
            }
            "recover_portable_illustrated_options_upload" => {
                Self::Restore(RestoreMode::illustrated(params, "name", false)?)
            }
            "recover_portable_illustrated_selected_upload" => {
                Self::Restore(RestoreMode::illustrated(params, "name", true)?)
            }
            "storage_clear_books_upload" => Self::ClearBooks,
            _ => return Ok(None),
        }))
    }

    pub(super) fn json(
        self,
        state: &ServerState,
        params: &Map<String, Value>,
    ) -> Result<Value, String> {
        self.execute(state, params, |limit| {
            let text = value(params, "data")?
                .as_str()
                .ok_or_else(|| invalid("data"))?;
            decode(text, limit)
        })
    }

    fn execute(
        self,
        state: &ServerState,
        params: &Map<String, Value>,
        open: impl FnOnce(u64) -> Result<File, String>,
    ) -> Result<Value, String> {
        match self {
            Self::Import => import(state, params, open),
            Self::Restore(mode) => restore_upload(state, params, mode, open),
            Self::ClearBooks => clear_books(state, params, open),
        }
    }
}

/// The authenticated HTTP owner supplies a reader bounded to this frame's
/// raw bytes. Do not forward arbitrary methods or params to JSON dispatch.
pub(crate) fn dispatch_document(
    state: &ServerState,
    method: &str,
    params: &Value,
    reader: &mut dyn Read,
    length: u64,
) -> Result<Value, String> {
    let params = params.as_object().ok_or(INVALID)?;
    let document = Document::parse(method, params)?.ok_or(INVALID)?;
    let permits_review = matches!(
        &document,
        Document::ClearBooks
            | Document::Restore(
                RestoreMode::Checked(_)
                    | RestoreMode::RecoveryChecked(_)
                    | RestoreMode::RecoverySelected(..)
                    | RestoreMode::PortableSelected(..)
                    | RestoreMode::IllustratedSelected(..)
            )
    );
    if params.keys().any(|key| match key.as_str() {
        "name" => false,
        "operationId" => !matches!(
            &document,
            Document::Restore(RestoreMode::Preview | RestoreMode::Checked(_))
        ),
        "previewId" => !permits_review,
        "withChoices" => !matches!(
            &document,
            Document::Restore(RestoreMode::RecoveryPreview | RestoreMode::RecoveryOptions)
        ),
        "slots" => !matches!(
            &document,
            Document::Restore(
                RestoreMode::RecoverySelected(..)
                    | RestoreMode::PortableSelected(..)
                    | RestoreMode::IllustratedSelected(..)
            )
        ),
        _ => true,
    }) {
        return Err(INVALID.into());
    }
    let run = || document.execute(state, params, |limit| stage(reader, limit, Some(length)));
    if let Some(id) = params.get("operationId") {
        if !restore::legacy_path(name(params, "backup.nrb")?) {
            return Err(INVALID.into());
        }
        restore::job::run(&state.db_path(), id.as_str().ok_or(INVALID)?, run)
    } else {
        run()
    }
}

fn import(
    state: &ServerState,
    params: &Map<String, Value>,
    open: impl FnOnce(u64) -> Result<File, String>,
) -> Result<Value, String> {
    let path = name(params, "book.epub")?;
    let extension = path
        .extension()
        .and_then(|ext| ext.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    let file = open(local::import_limit(&extension)?)?;
    let book = local::load_import_file(file, path)?;
    let _guard = lock(&state.db_lock);
    encode(local::save_import(&state.db_path(), book).map_err(archive_error)?)
}

/// A browser upload never supplies a path on the server.
fn clear_books(
    state: &ServerState,
    params: &Map<String, Value>,
    open: impl FnOnce(u64) -> Result<File, String>,
) -> Result<Value, String> {
    if restore::legacy_path(name(params, "backup.nrb")?) {
        return Err("libraryClear.backup".into());
    }
    let preview = super::opt_string(params, "previewId")?;
    let file = open(backup::MAX_FILE as u64).map_err(|error| {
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
    RecoveryOptions,
    RecoveryChecked(&'a str),
    RecoverySelected(&'a str, Vec<u32>),
    PortableOptions,
    PortableSelected(&'a str, Vec<u32>),
    IllustratedOptions,
    IllustratedSelected(&'a str, Vec<u32>),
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

    pub(super) fn recovery_preview(params: &Map<String, Value>) -> Result<Self, String> {
        match params.get("withChoices") {
            None | Some(Value::Bool(false)) => Ok(Self::RecoveryPreview),
            Some(Value::Bool(true)) => Ok(Self::RecoveryOptions),
            _ => Err("restore.invalid".into()),
        }
    }

    pub(super) fn recovery_checked(params: &'a Map<String, Value>) -> Result<Self, String> {
        if params.contains_key("slots") {
            return Err("restore.invalid".into());
        }
        Ok(Self::RecoveryChecked(Self::preview_id(params)?))
    }

    pub(super) fn recovery_selected(params: &'a Map<String, Value>) -> Result<Self, String> {
        let (id, slots) = Self::selection(params)?;
        Ok(Self::RecoverySelected(id, slots))
    }

    /// Only the dispatcher chooses the input kind. A browser supplies a
    /// name, a native client a path, and a confirmed terminal write a token.
    pub(super) fn portable(
        params: &'a Map<String, Value>,
        input: &str,
        selected: bool,
    ) -> Result<Self, String> {
        if !params.get(input).is_some_and(Value::is_string)
            || params.keys().any(|key| match key.as_str() {
                "data" => input != "name",
                "confirmed" => input != "token",
                "previewId" | "slots" => !selected,
                key => key != input,
            })
        {
            return Err("restore.invalid".into());
        }
        if selected {
            let (id, slots) = Self::selection(params)?;
            Ok(Self::PortableSelected(id, slots))
        } else {
            Ok(Self::PortableOptions)
        }
    }

    pub(super) fn illustrated(
        params: &'a Map<String, Value>,
        input: &str,
        selected: bool,
    ) -> Result<Self, String> {
        // Exactly the same input restrictions and canonical slot bitmap.
        // The method chooses the scope, never an untrusted body parameter.
        match Self::portable(params, input, selected)? {
            Self::PortableSelected(id, slots) => Ok(Self::IllustratedSelected(id, slots)),
            Self::PortableOptions => Ok(Self::IllustratedOptions),
            _ => Err("restore.invalid".into()),
        }
    }

    fn selection(params: &'a Map<String, Value>) -> Result<(&'a str, Vec<u32>), String> {
        // The fixed bitmap covers all 10,000 archive book positions without
        // raising the framed document's metadata budget.
        const BYTES: usize = 1_250;
        let id = Self::preview_id(params)?;
        let encoded = params
            .get("slots")
            .and_then(Value::as_str)
            .filter(|s| Some(s.len()) == base64::encoded_len(BYTES, true))
            .ok_or("restore.invalid")?;
        let bitmap = BASE64.decode(encoded).map_err(|_| "restore.invalid")?;
        if bitmap.len() != BYTES || BASE64.encode(&bitmap) != encoded {
            return Err("restore.invalid".into());
        }
        let mut slots = Vec::new();
        for (index, mut bits) in bitmap.into_iter().enumerate() {
            while bits != 0 {
                slots.push(index as u32 * 8 + bits.trailing_zeros());
                bits &= bits - 1;
            }
        }
        if slots.is_empty() {
            return Err("restore.invalid".into());
        }
        Ok((id, slots))
    }

    fn validate_format(&self, legacy: bool) -> Result<(), String> {
        let valid = match self {
            Self::RecoveryPreview
            | Self::RecoveryOptions
            | Self::RecoveryChecked(_)
            | Self::RecoverySelected(..) => legacy,
            Self::PortableOptions
            | Self::PortableSelected(..)
            | Self::IllustratedOptions
            | Self::IllustratedSelected(..) => !legacy,
            Self::Legacy(_) | Self::Preview | Self::Checked(_) => true,
        };
        if !valid {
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

fn restore_upload(
    state: &ServerState,
    params: &Map<String, Value>,
    mode: RestoreMode<'_>,
    open: impl FnOnce(u64) -> Result<File, String>,
) -> Result<Value, String> {
    let path = name(params, "backup.nrb").map_err(|error| mode.upload_error(error))?;
    let old = restore::legacy_path(path);
    mode.validate_format(old)?;
    let limit = if old {
        legacy::MAX_FILE_BYTES
    } else {
        backup::MAX_FILE
    };
    let file = open(limit as u64).map_err(|error| mode.upload_error(error))?;
    restore(state, file, old, mode)
}

pub(super) fn restore(
    state: &ServerState,
    file: File,
    old: bool,
    mode: RestoreMode<'_>,
) -> Result<Value, String> {
    // Terminal handoffs have no filename, so enforce the mode here as well.
    mode.validate_format(old)?;
    let db = state.db_path();
    let input = PreparedRestore::read(file, old);
    let recover = |approved: restore::ApprovedRecovery| {
        // Recovery must never create a library or migrate preferences.
        let _guard = lock(&state.db_lock);
        encode(approved.apply().map_err(restore::checked_error)?)
    };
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
        RestoreMode::RecoveryOptions => {
            let archive = input.map_err(restore::checked_error)?;
            let _guard = lock(&state.db_lock);
            encode(
                archive
                    .missing_options(&db)
                    .map_err(restore::checked_error)?,
            )
        }
        RestoreMode::RecoveryChecked(id) => {
            let approved = input
                .and_then(|archive| archive.confirm_missing(&db, id))
                .map_err(restore::checked_error)?;
            recover(approved)
        }
        RestoreMode::RecoverySelected(id, slots) => {
            let approved = input
                .and_then(|archive| archive.confirm_missing_selected(&db, id, slots))
                .map_err(restore::checked_error)?;
            recover(approved)
        }
        RestoreMode::IllustratedOptions => {
            let archive = input.map_err(restore::checked_error)?;
            let _guard = lock(&state.db_lock);
            encode(
                archive
                    .portable_illustrated_options(&db)
                    .map_err(restore::checked_error)?,
            )
        }
        RestoreMode::IllustratedSelected(id, slots) => {
            let approved = input
                .and_then(|archive| archive.confirm_portable_illustrated_selected(&db, id, slots))
                .map_err(restore::checked_error)?;
            recover(approved)
        }
        RestoreMode::PortableOptions => {
            let archive = input.map_err(restore::checked_error)?;
            let _guard = lock(&state.db_lock);
            encode(
                archive
                    .portable_missing_options(&db)
                    .map_err(restore::checked_error)?,
            )
        }
        RestoreMode::PortableSelected(id, slots) => {
            let approved = input
                .and_then(|archive| archive.confirm_portable_missing_selected(&db, id, slots))
                .map_err(restore::checked_error)?;
            recover(approved)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
