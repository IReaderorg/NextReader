use serde_json::{Value, json};
use std::io;

pub(crate) type CliResult<T> = Result<T, CliError>;

#[derive(Debug)]
pub(crate) struct CliError {
    pub(crate) code: &'static str,
    details: Option<Value>,
}

impl CliError {
    pub(crate) fn new(code: &'static str) -> Self {
        Self {
            code,
            details: None,
        }
    }
    pub(crate) fn with_details(mut self, details: Value) -> Self {
        self.details = Some(details);
        self
    }
    pub(crate) fn io(error: io::Error) -> Self {
        Self::new(match error.kind() {
            io::ErrorKind::AlreadyExists => "conflict",
            io::ErrorKind::NotFound => "not_found",
            io::ErrorKind::PermissionDenied => "permission",
            io::ErrorKind::TimedOut => "timeout",
            io::ErrorKind::WouldBlock => "busy",
            io::ErrorKind::InvalidInput => "invalid_input",
            _ => "storage",
        })
    }

    /// The engine also has older free-form failures. They can include paths,
    /// text or responses. Preserve only known categories on this boundary.
    pub(crate) fn engine(cause: String) -> Self {
        let code = match cause.as_str() {
            "plugin.invalid" => "invalid_input",
            "plugin.unsupported" => "incompatible",
            "plugin.mismatch" => "conflict",
            "plugin.network" => "unavailable",
            "plugin.storage" => "storage",
            "translation.busy" | "speech.busy" | "tracking.busy" | "cloud.busy" => "busy",
            "translation.credentials"
            | "tracking.credentials"
            | "cloud.account"
            | "cloud.credentials"
            | "cloud.device" => "permission",
            "cloud.empty" => "not_found",
            "cloud.requeue" | "cloud.manifest" => "conflict",
            "translation.tooLarge" | "speech.tooLarge" => "limit",
            "translation.unavailable"
            | "translation.badResponse"
            | "speech.unavailable"
            | "speech.badResponse"
            | "tracking.unavailable"
            | "tracking.invalidResponse"
            | "tracking.pending"
            | "cloud.config"
            | "cloud.remote"
            | "cloud.network"
            | "cloud.rejected"
            | "syncConfig.review"
            | "rules.server" => "unavailable",
            "translation.rejected"
            | "translation.empty"
            | "speech.rejected"
            | "tracking.rejected"
            | "cloud.invalid"
            | "syncConfig.invalid"
            | "speech.endpoint" => "invalid_input",
            "translation.interrupted" => "interrupted",
            "translation.storage"
            | "speech.storage"
            | "tracking.storage"
            | "rules.storage"
            | "syncConfig.storage" => "storage",
            "profile.busy" | "trace.busy" | "diagnostics.busy" | "database is locked" => "busy",
            "trace.invalid" => "invalid_input",
            "trace.unsafe" => "permission",
            "trace.storage" => "storage",
            "trace.corrupt" | "diagnostics.damaged" => "damaged",
            "trace.random" => "unavailable",
            "trace.confirmation" => "confirmation_required",
            "diagnostics.schema" => "incompatible",
            "profile.storage" | "cloud.storage" => "storage",
            "profile.unsafe" | "profile.locked" => "permission",
            "profile.damaged" => "damaged",
            "transfer.invalid" | "restore.invalid" => "invalid_input",
            "transfer.storage" => "storage",
            "transfer.confirmation" | "downloads.confirmation" | "translation.confirmation" => {
                "confirmation_required"
            }
            "downloads.paused" => "conflict",
            "EPUB export is too large" => "limit",
            "export.selection" | "export.typography" => "invalid_input",
            "export.imagesRequired" | "export.translation" => "unavailable",
            "Cannot export a book with unavailable chapters." => "conflict",
            "collection.invalid"
            | "chapterFlags.invalid"
            | "Enter a collection name of 1 to 80 characters."
            | "Invalid reading progress." => "invalid_input",
            "collection.unavailable" | "chapterFlags.unavailable" => "unavailable",
            "collection.storage" => "storage",
            "collection.schema" => "incompatible",
            "collection.busy" => "busy",
            "categoryRule.membershipLimit" | "categoryRule.full" => "limit",
            "The selection changed. Refresh your library."
            | "A category was removed. Refresh your library." => "conflict",
            "No such book." => "not_found",
            "diagnostics.limit" => "limit",
            "source.invalid" | "downloads.invalid" | "comparison.invalid" | "update.invalid" => {
                "invalid_input"
            }
            "source.permission" | "source.disabled" | "downloads.permission" => "permission",
            "downloads.busy" | "comparison.busy" | "update.busy" => "busy",
            "downloads.storage"
            | "source.storage"
            | "refresh.storage"
            | "catalog.storage"
            | "registry.unavailable" => "storage",
            "registry.invalid" => "damaged",
            "source.unavailable" | "comparison.failed" | "downloads.unavailable" => "unavailable",
            "catalog.verification" => "verification_required",
            "diagnostics.unavailable" | "platform.unavailable" => "unavailable",
            _ if cause.contains("verification_required") => "verification_required",
            _ if cause.ends_with(".cancelled") => "interrupted",
            _ if cause.ends_with(".stale") || cause.ends_with(".conflict") => "conflict",
            _ if cause.ends_with(".missing") || cause.ends_with(".not_found") => "not_found",
            _ if cause.ends_with(".consent") => "consent_required",
            _ if cause.ends_with(".timeout") => "timeout",
            _ if cause.ends_with(".limit") => "limit",
            _ => "engine",
        };
        Self::new(code)
    }
    pub(crate) fn exit(&self) -> u8 {
        match self.code {
            "invalid_input" | "limit" => 2,
            "not_found" => 3,
            "permission"
            | "confirmation_required"
            | "consent_required"
            | "verification_required" => 4,
            "conflict" | "busy" => 5,
            "damaged" | "storage" => 6,
            "unavailable" => 7,
            "incompatible" | "regression" => 8,
            "contract" | "architecture_regression" => 9,
            "timeout" => 124,
            "interrupted" => 130,
            _ => 1,
        }
    }

    pub(crate) fn body(&self, spanish: bool) -> Value {
        let (message, hint) = crate::messages::failure(self.code, spanish);
        let mut body = json!({"code":self.code,"message":message,"hint":hint});
        if let Some(details) = &self.details {
            body["details"] = details.clone()
        }
        body
    }
}
impl From<io::Error> for CliError {
    fn from(error: io::Error) -> Self {
        Self::io(error)
    }
}
impl From<serde_json::Error> for CliError {
    fn from(error: serde_json::Error) -> Self {
        Self::new(if error.is_io() { "storage" } else { "contract" })
    }
}
