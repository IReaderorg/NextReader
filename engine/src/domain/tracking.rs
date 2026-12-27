//! Public tracking v1 contracts and provider-independent reading decisions.
//! A view only includes the book the user asked to see.
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TrackingLinkedBook {
    pub book_id: u32,
    pub title: String,
    pub chapter: u32,
    pub chapter_count: u32,
    /// Present for a progress review only. Never sent to a tracker.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub review_key: Option<String>,
}

#[derive(Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum TrackingProgressState {
    Ready,
    Missing,
    Inactive,
    NotAhead,
    BeyondTotal,
    Shared,
}

/// Manual sync advances existing, active provider entries. It never creates
/// a remote entry, changes its reading status or changes a rating.
#[derive(Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TrackingProgressItem {
    pub book: TrackingLinkedBook,
    pub title: TrackerTitle,
    pub previous: Option<Reading>,
    pub state: TrackingProgressState,
}

impl TrackingProgressItem {
    pub(crate) fn review(book: TrackingLinkedBook, link: TrackingLink, shared: bool) -> Self {
        use TrackingProgressState::*;
        let state = match link.last {
            _ if shared => Shared,
            None => Missing,
            Some(entry)
                if !matches!(
                    entry.status,
                    ReadingStatus::Reading | ReadingStatus::Repeating
                ) =>
            {
                Inactive
            }
            Some(_)
                if book.chapter > book.chapter_count
                    || book.chapter > 1_000_000
                    || (link.title.chapters > 0 && book.chapter > link.title.chapters as u32) =>
            {
                BeyondTotal
            }
            Some(entry) if entry.advance(book.chapter as i32).is_none() => NotAhead,
            Some(_) => Ready,
        };
        Self {
            book,
            title: link.title,
            previous: link.last,
            state,
        }
    }

    pub(crate) fn advance(&self) -> Option<Reading> {
        if self.state != TrackingProgressState::Ready {
            return None;
        }
        self.previous?
            .advance(i32::try_from(self.book.chapter).ok()?)
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct TrackingSyncEvent {
    pub at_seconds: u32,
    pub automatic: bool,
    pub success: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackingSyncPolicy {
    pub enabled: bool,
    pub minutes: u32,
    pub wifi: bool,
    pub history: Vec<TrackingSyncEvent>,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq, Hash)]
#[serde(rename_all = "camelCase")]
pub enum Tracker {
    AniList,
    MyAnimeList,
    Kitsu,
    MangaUpdates,
    MyNovelList,
}

impl Tracker {
    pub const ALL: [Self; 5] = [
        Self::AniList,
        Self::MyAnimeList,
        Self::Kitsu,
        Self::MangaUpdates,
        Self::MyNovelList,
    ];
    pub fn key(self) -> &'static str {
        match self {
            Self::AniList => "aniList",
            Self::MyAnimeList => "myAnimeList",
            Self::Kitsu => "kitsu",
            Self::MangaUpdates => "mangaUpdates",
            Self::MyNovelList => "myNovelList",
        }
    }

    pub(crate) fn scores(self) -> bool {
        self != Self::MangaUpdates
    }
    pub(crate) fn rereading(self) -> bool {
        !matches!(self, Self::MangaUpdates | Self::MyNovelList)
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum TrackIssue {
    Unavailable,
    Credentials,
    Busy,
    Rejected,
    InvalidResponse,
    Storage,
    Stale,
    Conflict,
    Pending,
}

impl TrackIssue {
    pub fn public(self) -> String {
        match self {
            Self::Unavailable => "tracking.unavailable",
            Self::Credentials => "tracking.credentials",
            Self::Busy => "tracking.busy",
            Self::Rejected => "tracking.rejected",
            Self::InvalidResponse => "tracking.invalidResponse",
            Self::Storage => "tracking.storage",
            Self::Stale => "tracking.stale",
            Self::Conflict => "tracking.conflict",
            Self::Pending => "tracking.pending",
        }
        .into()
    }
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum ReadingStatus {
    Reading,
    Complete,
    Hold,
    Dropped,
    Planned,
    Repeating,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Reading {
    pub chapter: i32,
    pub status: ReadingStatus,
    /// None always preserves the remote rating.
    pub score: Option<i32>,
}

impl Reading {
    pub(crate) fn valid(self, tracker: Tracker) -> bool {
        (0..=1_000_000).contains(&self.chapter)
            && (self.status != ReadingStatus::Repeating || tracker.rereading())
            && self
                .score
                .is_none_or(|score| tracker.scores() && (1..=10).contains(&score))
    }

    pub(crate) fn advance(self, chapter: i32) -> Option<Self> {
        (chapter > self.chapter
            && matches!(
                self.status,
                ReadingStatus::Reading | ReadingStatus::Repeating
            ))
        .then_some(Self {
            chapter,
            status: self.status,
            score: None,
        })
    }
}

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TrackerTitle {
    pub id: String,
    pub title: String,
    pub chapters: i32,
}

#[derive(Clone, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TrackingLink {
    pub title: TrackerTitle,
    pub last: Option<Reading>,
    pub automatic: bool,
}

impl TrackingLink {
    pub(crate) fn should_check(&self, chapter: i32) -> bool {
        self.automatic
            && self.last.is_some_and(|last| chapter > last.chapter)
            && (self.title.chapters == 0 || chapter <= self.title.chapters)
    }
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackerInfo {
    pub tracker: Tracker,
    pub connected: bool,
    pub name: String,
    pub host: Option<String>,
    pub count: i32,
    pub link: Option<TrackingLink>,
    pub issue: Option<TrackIssue>,
    pub unreadable: bool,
    pub revision: String,
    pub registration: Option<String>,
    pub redirect: Option<String>,
    pub scores: bool,
    pub rereading: bool,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum TrackingMethod {
    Token,
    KitsuPassword,
    AniListCode,
    Refresh,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TrackingSignIn {
    pub tracker: Tracker,
    pub method: TrackingMethod,
    pub secret: String,
    pub client_id: String,
    pub username: String,
    pub code: String,
    pub origin: Option<String>,
    pub replace_revision: Option<String>,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct TrackingAuthorization {
    pub url: String,
    pub attempt_id: Option<String>,
}

#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum TrackingAction {
    Disconnect,
    Link,
    Unlink,
    Automatic,
    Refresh,
    Send,
}

#[derive(Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TrackingChange {
    pub tracker: Tracker,
    pub revision: String,
    pub action: TrackingAction,
    pub book_id: Option<u32>,
    pub title: Option<TrackerTitle>,
    pub enabled: Option<bool>,
    pub reading: Option<Reading>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub review_key: Option<String>,
}

impl TrackingChange {
    pub fn validate(&self) -> Result<(), TrackIssue> {
        if self.book_id.is_some() != (self.action != TrackingAction::Disconnect)
            || self.book_id == Some(0)
            || self.title.is_some() != (self.action == TrackingAction::Link)
            || self.enabled.is_some() != (self.action == TrackingAction::Automatic)
            || self.reading.is_some() != (self.action == TrackingAction::Send)
            || self.reading.is_some_and(|v| !v.valid(self.tracker))
            || self.review_key.as_ref().is_some_and(|key| {
                (self.action != TrackingAction::Send && self.enabled != Some(true))
                    || key.len() != 64
                    || !key.bytes().all(|byte| byte.is_ascii_hexdigit())
            })
        {
            return Err(TrackIssue::Rejected);
        }
        Ok(())
    }
}

macro_rules! redacted {
    ($($kind:ty),+) => {$(
        impl std::fmt::Debug for $kind {
            fn fmt(&self,f:&mut std::fmt::Formatter<'_>)->std::fmt::Result {
                f.debug_struct(stringify!($kind)).finish_non_exhaustive()
            }
        }
    )+};
}
redacted!(
    Reading,
    TrackerTitle,
    TrackingLink,
    TrackerInfo,
    TrackingSignIn,
    TrackingAuthorization,
    TrackingChange
);
