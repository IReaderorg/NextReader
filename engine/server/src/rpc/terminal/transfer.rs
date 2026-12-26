//! Same-profile file exchange for the authenticated loopback terminal. The
//! sender owns a short-lived private directory. No RPC accepts a path.
use super::super::{bool_of, collection_lock, encode, lock, string, typed, u32_of, upload};
use crate::ServerState;
use nextreader_engine::data::{backup, local, ownership};
use nextreader_engine::domain::{EpubOptions, EpubTypography, valid_position_revision};
use serde_json::{Value, json};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, ErrorKind},
    path::{Path, PathBuf},
};

const INVALID: &str = "transfer.invalid";
const UNSAFE: &str = "profile.unsafe";
const STORAGE: &str = "profile.storage";

pub fn valid_name(name: &str) -> bool {
    !name.is_empty() && name.len() <= 1024 && !name.contains(['/', '\\', ':', '\0'])
}

/// Check each existing directory in the path, including any junctions.
pub fn check_directory(path: &Path) -> io::Result<()> {
    let absolute = std::path::absolute(path)?;
    for directory in absolute.ancestors() {
        let meta = directory.symlink_metadata()?;
        if ownership::link(&meta) || !meta.is_dir() {
            return Err(ErrorKind::PermissionDenied.into());
        }
    }
    Ok(())
}

pub struct Handoff {
    directory: PathBuf,
    token: String,
    owner: bool,
}

impl Handoff {
    /// Reserve a fresh directory using the CLI's private directory policy.
    pub fn reserve(root: &Path, create: impl FnOnce(&Path) -> io::Result<()>) -> io::Result<Self> {
        let mut bytes = [0; 16];
        getrandom::fill(&mut bytes).map_err(|_| io::Error::other("transfer.random"))?;
        let token = format!("{:032x}", u128::from_le_bytes(bytes));
        let mut slot = Self::resolve(root, token)?;
        create(&slot.directory)?;
        slot.owner = true;
        Ok(slot)
    }

    fn resolve(root: &Path, token: String) -> io::Result<Self> {
        if token.len() != 32
            || !token
                .bytes()
                .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
        {
            return Err(ErrorKind::InvalidInput.into());
        }
        check_directory(root)?;
        Ok(Self {
            directory: root.join(format!(".nextreader-transfer-{token}")),
            token,
            owner: false,
        })
    }

    pub fn token(&self) -> &str {
        &self.token
    }

    fn path(&self) -> io::Result<PathBuf> {
        check_directory(&self.directory)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            if self.directory.symlink_metadata()?.permissions().mode() & 0o077 != 0 {
                return Err(ErrorKind::PermissionDenied.into());
            }
        }
        Ok(self.directory.join("payload"))
    }

    pub fn write(&self) -> io::Result<File> {
        ownership::open_single(
            &self.path()?,
            OpenOptions::new().write(true).create_new(true),
        )
    }

    pub fn read(&self) -> io::Result<File> {
        ownership::open_single(&self.path()?, OpenOptions::new().read(true))
    }
}

impl Drop for Handoff {
    fn drop(&mut self) {
        if self.owner
            && let Ok(path) = self.path()
        {
            // Never recurse into an unexpected tree or remove unrelated files.
            if let Ok(file) = self.read() {
                drop(file);
                let _ = fs::remove_file(path);
            }
            let _ = fs::remove_dir(&self.directory);
        }
    }
}

fn file_error(error: io::Error) -> String {
    match error.kind() {
        ErrorKind::PermissionDenied => UNSAFE,
        ErrorKind::InvalidInput => INVALID,
        ErrorKind::AlreadyExists => "transfer.conflict",
        _ => STORAGE,
    }
    .into()
}

/// The archive's parser validates input and merges against a fresh snapshot.
/// Keep private parser diagnostics on this side of the terminal boundary.
pub fn archive_error(error: String) -> String {
    match error.as_str() {
        "profile.busy"
        | "profile.unsafe"
        | "profile.storage"
        | "profile.damaged"
        | "restore.stale"
        | "restore.invalid"
        | "restore.limit"
        | "diagnostics.timeout" => error,
        backup::LIMIT => "restore.limit".into(),
        _ if error.starts_with("Could not access the library:") => STORAGE.into(),
        _ => INVALID.into(),
    }
}

fn epub_error(error: String) -> String {
    match error.as_str() {
        "export.selection"
        | "export.missing"
        | "export.imagesRequired"
        | "export.translation"
        | "export.typography"
        | "export.stale"
        | "transfer.storage"
        | "No such book."
        | "Cannot export a book with unavailable chapters."
        | "EPUB export is too large" => error,
        _ => archive_error(error),
    }
}

pub(super) fn dispatch(state: &ServerState, method: &str, params: &Value) -> Result<Value, String> {
    let params = params.as_object().ok_or(INVALID)?;
    let slot =
        Handoff::resolve(&state.config.data_dir, string(params, "token")?).map_err(file_error)?;
    let db = state.db_path();
    match method {
        "terminal_import_book" => {
            let name = string(params, "name")?;
            if !valid_name(&name) {
                return Err(INVALID.into());
            }
            let book = local::load_import_file(slot.read().map_err(file_error)?, Path::new(&name))
                .map_err(|_| INVALID)?;
            let _guard = lock(&state.db_lock);
            let inserted = local::save_import(&db, book).map_err(archive_error)?;
            Ok(json!({"bookId":inserted.id,"chapters":inserted.chapter_count}))
        }
        "terminal_export_book" => {
            if params.contains_key("selection")
                || params.contains_key("previewId")
                || params.contains_key("typography")
                || params.contains_key("wholeBook")
            {
                return Err(INVALID.into());
            }
            let id = u32_of(params, "bookId")?;
            let options = if params.contains_key("options") {
                typed(params, "options")?
            } else {
                Default::default()
            };
            let book = {
                let _guard = lock(&state.db_lock);
                local::epub_for_export(&db, id)?
            };
            let output = book.write_to(options, slot.write().map_err(file_error)?)?;
            encode(output.metadata().map_err(file_error)?.len())
        }
        "terminal_export_selected_epub" | "terminal_export_styled_epub" => {
            let id = u32_of(params, "bookId").map_err(|_| INVALID)?;
            if id == 0 {
                return Err(INVALID.into());
            }
            let options: EpubOptions = typed(params, "options").map_err(|_| INVALID)?;
            let (typography, whole_book) = if method == "terminal_export_styled_epub" {
                if options.relaxed_spacing {
                    return Err("export.typography".into());
                }
                let style: EpubTypography =
                    typed(params, "typography").map_err(|_| "export.typography")?;
                style.validate()?;
                (
                    Some(style),
                    bool_of(params, "wholeBook").map_err(|_| INVALID)?,
                )
            } else {
                if params.contains_key("typography") || params.contains_key("wholeBook") {
                    return Err(INVALID.into());
                }
                (None, false)
            };
            // Only explicit whole-book requests can omit the reviewed selection.
            let (book, language) = if whole_book {
                if params.contains_key("selection") || params.contains_key("previewId") {
                    return Err(INVALID.into());
                }
                let _guard = lock(&state.db_lock);
                (local::epub_for_export(&db, id).map_err(epub_error)?, None)
            } else {
                let revision = params
                    .get("previewId")
                    .and_then(Value::as_str)
                    .filter(|value| valid_position_revision(value))
                    .ok_or(INVALID)?;
                let selection =
                    super::super::epub_selection(params.get("selection").ok_or(INVALID)?)
                        .map_err(|_| INVALID)?;
                let _guard = lock(&state.db_lock);
                let (book, review) =
                    local::selected_epub(&db, id, &selection, revision).map_err(epub_error)?;
                (book, review.language)
            };
            let output = book
                .write_styled(
                    options,
                    language.as_deref(),
                    typography.as_ref(),
                    slot.write().map_err(file_error)?,
                )
                .map_err(epub_error)?;
            encode(output.metadata().map_err(file_error)?.len())
        }
        "terminal_backup_create" | "terminal_backup_create_without_covers" => {
            // As with configured-folder saves, migrate the original preferences
            // under the shared lock. Export owns its SQLite read transaction.
            drop(collection_lock(state)?);
            let include = (method == "terminal_backup_create_without_covers").then_some(false);
            let file = slot.write().map_err(file_error)?;
            let output = backup::export_configured_to(&db, file, include).map_err(|error| {
                match error.as_str() {
                    backup::LIMIT => "restore.limit",
                    "profile.busy" => "profile.busy",
                    "profile.unsafe" => "profile.unsafe",
                    "profile.damaged" => "profile.damaged",
                    _ => STORAGE,
                }
            })?;
            encode(output.metadata().map_err(file_error)?.len())
        }
        "terminal_recover_legacy_checked"
        | "terminal_recover_legacy_selected"
        | "terminal_recover_portable_selected"
        | "terminal_recover_portable_illustrated_selected"
        | "terminal_backup_restore"
        | "terminal_backup_restore_checked" => {
            if !bool_of(params, "confirmed")? {
                return Err("transfer.confirmation".into());
            }
            let (legacy, mode) = match method {
                "terminal_recover_portable_illustrated_selected" => (
                    false,
                    upload::RestoreMode::illustrated(params, "token", true)?,
                ),
                "terminal_recover_portable_selected" => {
                    (false, upload::RestoreMode::portable(params, "token", true)?)
                }
                "terminal_recover_legacy_selected" => {
                    (true, upload::RestoreMode::recovery_selected(params)?)
                }
                "terminal_recover_legacy_checked" => {
                    (true, upload::RestoreMode::recovery_checked(params)?)
                }
                "terminal_backup_restore_checked" => (
                    bool_of(params, "legacy")?,
                    upload::RestoreMode::checked(params)?,
                ),
                "terminal_backup_restore" => (
                    bool_of(params, "legacy")?,
                    upload::RestoreMode::Legacy(true),
                ),
                _ => return Err(INVALID.into()),
            };
            let input = slot.read().map_err(file_error)?;
            upload::restore(state, input, legacy, mode).map_err(archive_error)
        }
        _ => Err("platform.unavailable".into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ServerConfig;

    fn private(directory: &Path) -> io::Result<()> {
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            fs::DirBuilder::new().mode(0o700).create(directory)
        }
        #[cfg(not(unix))]
        fs::create_dir(directory)
    }

    #[test]
    fn malformed_names_and_tokens_never_resolve_paths_or_create_a_database() {
        let root = tempfile::tempdir().expect("profile");
        let state = ServerState::new(ServerConfig::new(root.path())).expect("server");
        for token in ["", "../vault.json", "a", "1234567890123456789012345678901/"] {
            for method in [
                "terminal_backup_create",
                "terminal_backup_create_without_covers",
                "terminal_recover_legacy_checked",
            ] {
                let result = dispatch(&state, method, &json!({"token":token}));
                assert_eq!(result.expect_err("bad token"), INVALID);
            }
        }
        let slot = Handoff::reserve(root.path(), private).expect("private slot");
        let params = json!({"name":"../sensitive.epub","token":slot.token()});
        assert_eq!(
            dispatch(&state, "terminal_import_book", &params).expect_err("bad name"),
            INVALID
        );
        let unconfirmed = json!({"token":slot.token(),"legacy":false,"confirmed":false});
        for operation in [
            "terminal_backup_restore",
            "terminal_backup_restore_checked",
            "terminal_recover_legacy_checked",
        ] {
            assert_eq!(
                dispatch(&state, operation, &unconfirmed).expect_err("confirmation"),
                "transfer.confirmation"
            );
        }
        let confirmed = json!({"token":slot.token(),"confirmed":true, "previewId":"bad"});
        assert_eq!(
            dispatch(&state, "terminal_recover_legacy_checked", &confirmed)
                .expect_err("bad review before opening file"),
            "restore.invalid"
        );
        assert!(!Path::new(&state.db_path()).exists());
    }

    #[test]
    fn handoff_refuses_to_replace_payload_and_leaves_unrelated_files_alone() {
        use std::io::Write;
        let root = tempfile::tempdir().expect("profile");
        let slot = Handoff::reserve(root.path(), private).expect("slot");
        let extra = slot.directory.join("unrelated");
        fs::write(&extra, b"preserve").expect("unrelated");
        slot.write()
            .expect("payload")
            .write_all(b"first")
            .expect("bytes");
        assert_eq!(
            slot.write().expect_err("no clobber").kind(),
            ErrorKind::AlreadyExists
        );
        assert_eq!(
            fs::read(slot.path().expect("slot")).expect("original"),
            b"first"
        );
        drop(slot);
        assert_eq!(fs::read(extra).expect("unrelated"), b"preserve");
    }

    #[cfg(unix)]
    #[test]
    fn redirected_parent_and_hard_linked_file_are_rejected() {
        use std::os::unix::fs::symlink;
        let root = tempfile::tempdir().expect("profile");
        let outside = tempfile::tempdir().expect("outside");
        symlink(outside.path(), root.path().join("link")).expect("redirect");
        assert!(Handoff::reserve(&root.path().join("link"), private).is_err());
        let slot = Handoff::reserve(root.path(), private).expect("slot");
        let existing = outside.path().join("existing");
        fs::write(&existing, b"preserve").expect("existing");
        fs::hard_link(&existing, slot.path().expect("slot")).expect("alias");
        assert_eq!(
            slot.read().expect_err("alias").kind(),
            ErrorKind::PermissionDenied
        );
        drop(slot);
        assert_eq!(fs::read(existing).expect("existing"), b"preserve");
    }
}
