//! Only standalone, deterministic actions can become replay inputs. The
//! recorded configuration is checked against this binary and never applied.
use super::{CliError, CliResult, Layer, Level, Scenario, telemetry};
use crate::fixture::{Preset, Recipe, VERSION};
use serde::{Deserialize, Serialize};

const SEED: u32 = 0;
pub(super) const MAX_EVENTS: usize = 16;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Network {
    Offline,
    Loopback,
}

pub(super) struct Plan {
    pub fixture: Recipe,
    pub operation: &'static str,
    pub network: Network,
    assertions: &'static [&'static str],
    guards: &'static [&'static str],
}

pub(super) fn damaged() -> CliError {
    CliError::new("damaged")
}

pub(super) fn plan(scenario: Scenario) -> CliResult<Plan> {
    use Scenario::*;
    // Assertions supplied to require() must be observed in this order.
    // Guards are early exits on missing fixture data or an interrupted child.
    let (preset, operation, assertions, guards): (_, _, &[&str], &[&str]) = match scenario {
        LibraryRoundtrip => (
            Preset::Small,
            "library",
            &["category", "progress", "unfile"],
            &[],
        ),
        ShelfSelection => (
            Preset::Small,
            "library",
            &["selection", "markRead", "undo"],
            &["selectionUndo"],
        ),
        DownloadAndRead => (
            Preset::Downloads,
            "downloads",
            &[
                "interruptedJobs",
                "retry",
                "pauseReopen",
                "retryOffline",
                "resume",
                "cancelKeepsCompleted",
                "queueAgain",
                "offlineRead",
            ],
            &["linkedBook", "ordinal", "chapter"],
        ),
        BackupRestore => (
            Preset::Small,
            "backup",
            &[
                "truncatedBackup",
                "rejectWithoutChanges",
                "preview",
                "restore",
                "repeatRestore",
                "restoredMark",
            ],
            &["originalBook", "restoredBook"],
        ),
        BackupRecovery => (
            Preset::Empty,
            "backup",
            &[
                "legacyPreview",
                "legacyReopen",
                "partialArchive",
                "retryArchive",
            ],
            &[],
        ),
        SourceReplacement => (
            Preset::Small,
            "migration",
            &["sourcePreview", "sourceApply", "staleRefresh", "sourceUndo"],
            &["linkedBook"],
        ),
        ReaderAnnotations => (
            Preset::Reader,
            "annotations",
            &["multilingual", "reopenedMarks", "reopenedPosition"],
            &[],
        ),
        ReaderSettings => (
            Preset::Rtl,
            "reading",
            &["stalePreference", "readerSettings", "resetRule"],
            &[],
        ),
        TranslationReopen => (
            Preset::Translation,
            "translation",
            &["glossary", "reopenedTranslation", "staleTranslation"],
            &["savedTranslation", "linkedBook", "firstChapter"],
        ),
        TranslationRetry => (
            Preset::Translation,
            "translation",
            &["translationConsent", "gatewayTimeout", "translatedReopen"],
            &["translationTask", "translationSubmitted"],
        ),
        SpeechSession => (
            Preset::Speech,
            "speech",
            &[
                "passageBounds",
                "passageBounds",
                "speechConsent",
                "initialSpeech",
                "speechInterrupted",
                "listeningReopen",
                "speechReplay",
                "nextChapterSpeech",
                "nextChapterReopen",
            ],
            &["selectedVoice", "voiceProfile", "speechWorker"],
        ),
        SyncConflict => (
            Preset::Conflicts,
            "sync",
            &["resolve", "staleChoice", "remotePosition"],
            &["conflict"],
        ),
        SyncReconnect => (
            Preset::Offline,
            "sync",
            &[
                "syncOrigin",
                "offlineQueue",
                "freshApproval",
                "syncSelection",
                "expiredSession",
                "syncInterrupted",
                "preserveQueue",
                "syncReconnect",
                "signedOutPosition",
            ],
            &[],
        ),
        SourceLifecycle => return Err(damaged()),
    };
    let network = match scenario {
        TranslationRetry | SpeechSession | SyncReconnect => Network::Loopback,
        _ => Network::Offline,
    };
    Ok(Plan {
        fixture: Recipe::preset(preset, SEED),
        operation,
        network,
        assertions,
        guards,
    })
}

fn valid_revision(value: &str) -> bool {
    matches!(value.len(), 40 | 64)
        && value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

pub(super) fn revision() -> Option<&'static str> {
    option_env!("NEXTREADER_REVISION").filter(|value| valid_revision(value))
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Record {
    pub operation_id: String,
    pub revision: Option<String>,
    pub scenario: Scenario,
    pub fixture_version: u32,
    pub fixture: Recipe,
    pub network: Network,
    pub assertions: Vec<String>,
    pub failed_at: Option<String>,
    pub trace: Vec<telemetry::Event>,
}

impl Record {
    pub fn validate(&self) -> CliResult<()> {
        let expected = plan(self.scenario)?;
        if self.fixture_version != VERSION || self.fixture != expected.fixture {
            return Err(CliError::new("incompatible"));
        }
        let terminal = self.trace.last().ok_or_else(damaged)?;
        let checked = self.assertions.len();
        if self.network != expected.network
            || self
                .revision
                .as_deref()
                .is_some_and(|id| !valid_revision(id))
            || !telemetry::valid_id(&self.operation_id)
            || self.trace.len() > MAX_EVENTS
            || self
                .trace
                .iter()
                .any(|row| row.id != self.operation_id || !row.valid(Level::Timings))
            || terminal.operation != expected.operation
            || terminal.layer != Layer::Cli
            || terminal.success != self.failed_at.is_none()
            || !self.assertions.iter().map(String::as_str).eq(expected
                .assertions
                .iter()
                .copied()
                .take(checked))
        {
            return Err(damaged());
        }
        let consistent = match self.failed_at.as_deref() {
            None => checked == expected.assertions.len(),
            Some("engine" | "file" | "operation") => true,
            Some(stage) => {
                terminal.error.as_deref() == Some("contract")
                    && (expected.assertions.get(checked) == Some(&stage)
                        || expected.guards.contains(&stage))
            }
        };
        consistent.then_some(()).ok_or_else(damaged)
    }

    pub fn error(&self) -> Option<&str> {
        self.trace.last()?.error.as_deref()
    }
}
