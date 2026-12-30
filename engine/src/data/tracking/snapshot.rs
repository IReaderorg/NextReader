//! The device codec authenticates the provider and revision. Keep the v1
//! payload for active links. An absent book uses `held` instead of `book`,
//! retaining the whole record without growing a near-limit snapshot. Older
//! strict readers reject this private extension rather than activating it.
use super::{Result, http, provider};
use crate::domain::tracking::{Reading, TrackIssue, Tracker, TrackerTitle, TrackingLink};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use zeroize::{Zeroize, Zeroizing};

const MAX_UNITS: usize = 1_048_576;
const MAX_LINKS: usize = 2_000;

#[derive(Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub(super) struct Snapshot {
    pub provider: Tracker,
    pub token: String,
    pub id: String,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub origin: Option<String>,
    books: Vec<Binding>,
}

impl Drop for Snapshot {
    fn drop(&mut self) {
        self.token.zeroize()
    }
}

#[derive(Serialize, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub(super) struct Binding {
    #[serde(skip_serializing_if = "Option::is_none")]
    book: Option<u32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    held: Option<u32>,
    pub id: String,
    title: String,
    total: i32,
    #[serde(rename = "auto")]
    pub automatic: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reading: Option<Reading>,
}

impl Binding {
    fn link(&self) -> TrackingLink {
        TrackingLink {
            title: TrackerTitle {
                id: self.id.clone(),
                title: self.title.clone(),
                chapters: self.total,
            },
            automatic: self.automatic,
            last: self.reading,
        }
    }
}

impl Snapshot {
    pub fn new(
        provider: Tracker,
        token: String,
        origin: Option<String>,
        id: String,
        name: String,
    ) -> Self {
        Self {
            provider,
            token,
            id,
            name,
            origin,
            books: Vec::new(),
        }
    }

    pub fn replace_account(&mut self, mut verified: Self) -> Result<()> {
        if self.id != verified.id
            || self.origin != verified.origin
            || self.provider != verified.provider
        {
            return Err(TrackIssue::Conflict);
        }
        // Keep links, and drop the previous secret through the same zeroizing path.
        std::mem::swap(&mut self.token, &mut verified.token);
        std::mem::swap(&mut self.name, &mut verified.name);
        Ok(())
    }

    pub fn count(&self) -> i32 {
        self.books.len() as i32
    }

    pub fn detach(&mut self, missing: &HashSet<u32>) {
        for row in &mut self.books {
            if row.book.is_some_and(|id| missing.contains(&id)) {
                row.held = row.book.take();
            }
        }
    }

    pub fn matches_legacy(&self, mut candidate: Self) -> bool {
        // A retry compares the exact saved payload, never the set of book
        // numbers currently in use. A later insertion cannot claim a grant.
        for (stored, incoming) in self.books.iter().zip(&mut candidate.books) {
            if stored.held.is_some() {
                incoming.held = incoming.book.take();
            }
        }
        self == &candidate
    }

    pub fn linked_ids(&self) -> impl Iterator<Item = u32> + '_ {
        self.books.iter().filter_map(|binding| binding.book)
    }

    pub fn links(&self) -> impl Iterator<Item = (u32, TrackingLink)> + '_ {
        self.books
            .iter()
            .filter_map(|binding| Some((binding.book?, binding.link())))
    }

    pub fn link(&self, id: u32) -> Option<TrackingLink> {
        self.books
            .iter()
            .find(|row| row.book == Some(id))
            .map(Binding::link)
    }

    pub fn shares_title(&self, book: u32, title_id: &str) -> bool {
        self.books
            .iter()
            .any(|row| row.book.is_some_and(|id| id != book) && row.id == title_id)
    }

    pub fn binding(&mut self, id: u32) -> Result<&mut Binding> {
        self.books
            .iter_mut()
            .find(|row| row.book == Some(id))
            .ok_or(TrackIssue::Stale)
    }

    pub fn add(&mut self, book: u32, title: TrackerTitle, reading: Option<Reading>) -> Result<()> {
        if self.books.len() >= MAX_LINKS {
            return Err(TrackIssue::Storage);
        }
        self.books.push(Binding {
            book: Some(book),
            held: None,
            id: title.id,
            title: title.title,
            total: title.chapters,
            automatic: false,
            reading,
        });
        Ok(())
    }

    pub fn remove(&mut self, id: u32) -> Result<()> {
        let index = self
            .books
            .iter()
            .position(|row| row.book == Some(id))
            .ok_or(TrackIssue::Stale)?;
        self.books.swap_remove(index);
        Ok(())
    }

    pub fn decode_legacy(tracker: Tracker, raw: &str) -> Result<Self> {
        let state = Self::decode(tracker, raw)?;
        if state.books.iter().any(|row| row.held.is_some()) {
            return Err(TrackIssue::Storage);
        }
        Ok(state)
    }

    pub fn decode(tracker: Tracker, raw: &str) -> Result<Self> {
        if raw.len() > 3 * MAX_UNITS || raw.encode_utf16().count() > MAX_UNITS {
            return Err(TrackIssue::Storage);
        }
        let mut state: Self = serde_json::from_str(raw).map_err(|_| TrackIssue::Storage)?;
        if state.provider != tracker
            || !http::valid_token(&state.token)
            || state.books.len() > MAX_LINKS
            || !provider::valid_id(&state.id)
            || state.origin.is_some() != (tracker == Tracker::MyNovelList)
        {
            return Err(TrackIssue::Storage);
        }
        state.name = provider::clean_label(&state.name).map_err(|_| TrackIssue::Storage)?;
        if http::reflects_token(&state.token, &state.name) {
            return Err(TrackIssue::Storage);
        }
        if let Some(address) = state.origin.as_mut() {
            *address = http::origin(address).map_err(|_| TrackIssue::Storage)?;
        }
        let mut seen = HashSet::with_capacity(state.books.len());
        for row in &mut state.books {
            // An explicit new link may use a number retained by an inert row.
            // It has its own provider lookup, reading and automatic consent.
            let valid = match (row.book, row.held) {
                (Some(id), None) => id != 0 && seen.insert(id),
                (None, Some(id)) => id != 0,
                _ => false,
            };
            if !valid
                || !provider::valid_id(&row.id)
                || !(0..=1_000_000).contains(&row.total)
                || row.reading.is_some_and(|r| !r.valid(tracker))
            {
                return Err(TrackIssue::Storage);
            }
            row.title = provider::clean_label(&row.title).map_err(|_| TrackIssue::Storage)?;
            if http::reflects_token(&state.token, &row.title)
                || http::reflects_token(&state.token, &row.id)
            {
                return Err(TrackIssue::Storage);
            }
            row.automatic &= row.reading.is_some();
        }
        Ok(state)
    }

    pub fn encode(&self) -> Result<Zeroizing<String>> {
        let data = Zeroizing::new(serde_json::to_string(self).map_err(|_| TrackIssue::Storage)?);
        if data.encode_utf16().count() > MAX_UNITS {
            return Err(TrackIssue::Storage);
        }
        Ok(data)
    }
}
