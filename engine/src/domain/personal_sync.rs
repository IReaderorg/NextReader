//! Personal sync is independent of the app's public community routes.
//! The wire status contains no account identifiers, keys or tokens.
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct PersonalSelection {
    pub books: bool,
    pub chapters: bool,
    pub content: bool,
    pub progress: bool,
    pub tracking: bool,
    pub reader: bool,
    pub launch: bool,
    pub changes: bool,
    pub wifi: bool,
}

impl Default for PersonalSelection {
    fn default() -> Self {
        Self {
            books: true,
            chapters: true,
            content: false,
            progress: true,
            tracking: false,
            reader: false,
            launch: false,
            changes: false,
            wifi: false,
        }
    }
}

impl PersonalSelection {
    pub(crate) fn valid(self) -> bool {
        (!self.content || self.chapters)
            && (self.books || self.chapters || self.progress || self.tracking || self.reader)
    }
}

/// IReader SyncReaderSettings uses integer sp for line height, not a multiplier.
#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonalReader {
    pub font_size: u32,
    pub line_height: u32,
    pub paragraph_distance: u32,
    pub paragraph_indent: u32,
    pub immersive_mode: bool,
}

impl PersonalReader {
    pub(crate) fn valid(&self) -> bool {
        (1..=300).contains(&self.font_size)
            && self.line_height <= 500
            && self.paragraph_distance <= 500
            && self.paragraph_indent <= 500
    }

    /// Keep the full v1 range on the wire. The local baseline must reflect
    /// what our layout can actually display, or each timer tick sees an edit.
    pub(crate) fn for_nextreader(self) -> Self {
        let font_size = self.font_size.clamp(8, 180);
        // IReader stores absolute line heights. A large type size still
        // needs at least one full glyph line even beyond the regular slider.
        let line_height = self
            .line_height
            .clamp(font_size.max(20), font_size.max(100));
        Self {
            font_size,
            line_height,
            paragraph_distance: self.paragraph_distance.min(24),
            paragraph_indent: self.paragraph_indent.min(100),
            ..self
        }
    }

    pub(crate) fn merged(self, baseline: Option<Self>, remote: Self) -> Self {
        let Some(old) = baseline else { return remote };
        Self {
            font_size: if old.font_size == self.font_size {
                remote.font_size
            } else {
                self.font_size
            },
            line_height: if old.line_height == self.line_height {
                remote.line_height
            } else {
                self.line_height
            },
            paragraph_distance: if old.paragraph_distance == self.paragraph_distance {
                remote.paragraph_distance
            } else {
                self.paragraph_distance
            },
            paragraph_indent: if old.paragraph_indent == self.paragraph_indent {
                remote.paragraph_indent
            } else {
                self.paragraph_indent
            },
            immersive_mode: if old.immersive_mode == self.immersive_mode {
                remote.immersive_mode
            } else {
                self.immersive_mode
            },
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PersonalTrigger {
    Manual,
    Launch,
    Change,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PersonalProvider {
    Disabled,
    Supabase,
    Drive,
    WebDav,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonalStatus {
    pub provider: PersonalProvider,
    pub supabase_url: String,
    pub web_dav_url: String,
    pub has_drive: bool,
    pub revision: i64,
    pub url: String,
    pub connected: bool,
    pub shared_sign_in: bool,
    pub selection: PersonalSelection,
    pub last_synced_ms: i64,
    pub applied: u32,
    pub pending: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bookmark_conflicts: Option<u32>,
    pub reader: Option<PersonalReader>,
}

/// Book and chapter labels are from the local library. Slot numbers are
/// meaningful only for the corresponding account-bound snapshot.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonalBookmarkDifference {
    pub slot: u32,
    pub book: String,
    pub chapter: String,
    pub number: u32,
    pub local: bool,
    pub remote: bool,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonalBookmarkReview {
    pub preview_id: String,
    pub total: u32,
    pub choices: Vec<PersonalBookmarkDifference>,
}

/// Bounded preview for an explicit, download-only IReader recovery.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonalRecovery {
    pub added: u32,
    pub pending: u32,
    pub duplicates: u32,
    pub unavailable: u32,
    pub titles: Vec<String>,
    pub preview_id: String,
}

/// A position is valid only for the accompanying review. No source identity
/// or book URL is needed by the picker.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonalRecoveryBook {
    pub slot: u32,
    pub title: String,
    pub author: String,
    pub chapters: u32,
    pub downloaded: u32,
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PersonalRecoveryOptions {
    pub preview: PersonalRecovery,
    pub choices: Vec<PersonalRecoveryBook>,
}
