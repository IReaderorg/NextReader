//! Each tracker owns its request and response shape. A provider never sees a
//! library ID, a book path or any other provider's account.
mod anilist;
mod kitsu;
mod mal;
mod manga;
mod novel;

use super::{
    Result,
    http::{self, Request},
    snapshot::Snapshot,
};
use crate::domain::tracking::{Reading, ReadingStatus, TrackIssue, Tracker, TrackerTitle};
use TrackIssue::{Credentials, InvalidResponse, Rejected};
use Tracker::{AniList, Kitsu, MangaUpdates, MyAnimeList, MyNovelList};
use serde_json::{Value, json};
use zeroize::Zeroizing;

pub(super) fn host(tracker: Tracker) -> Option<&'static str> {
    match tracker {
        AniList => Some("graphql.anilist.co"),
        MyAnimeList => Some("api.myanimelist.net"),
        Kitsu => Some("kitsu.app"),
        MangaUpdates => Some("api.mangaupdates.com"),
        MyNovelList => None,
    }
}

pub(super) fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 96
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
}

pub(super) fn clean_label(raw: &str) -> Result<String> {
    if raw.len() > 1536 || raw.encode_utf16().count() > 512 {
        return Err(InvalidResponse);
    }
    let mut name = raw.trim().to_owned();
    name.retain(|c| {
        !c.is_control() && !matches!(c,'\u{202a}'..='\u{202e}'|'\u{2066}'..='\u{2069}')
    });
    let name = name.trim();
    if name.is_empty() {
        return Err(InvalidResponse);
    }
    Ok(name.to_owned())
}

fn label(value: &Value) -> Result<String> {
    clean_label(value.as_str().ok_or(InvalidResponse)?)
}
fn identifier(value: &Value) -> Result<String> {
    if let Some(number) = value.as_u64().filter(|n| *n > 0) {
        return Ok(number.to_string());
    }
    value
        .as_str()
        .filter(|s| valid_id(s))
        .map(str::to_owned)
        .ok_or(InvalidResponse)
}
fn numeric(value: &str) -> Result<u64> {
    value
        .parse::<u64>()
        .ok()
        .filter(|n| *n > 0)
        .ok_or(InvalidResponse)
}
fn rows(value: &Value) -> Result<&[Value]> {
    let list = value.as_array().ok_or(InvalidResponse)?;
    let limited = &list[..list.len().min(20)];
    if !limited.iter().all(Value::is_object) {
        return Err(InvalidResponse);
    }
    Ok(limited)
}
fn count(value: &Value) -> Result<i32> {
    if value.is_null() {
        return Ok(0);
    }
    value
        .as_f64()
        .filter(|n| (0.0..=1_000_000.0).contains(n))
        .map(|n| n as i32)
        .ok_or(InvalidResponse)
}
fn score(value: &Value, scale: f64) -> Option<i32> {
    let points = value.as_f64()? / scale;
    (points > 0.0 && points <= 10.0).then(|| (points.round() as i32).max(1))
}

fn title(id: &Value, name: &Value, total: &Value) -> Result<TrackerTitle> {
    Ok(TrackerTitle {
        id: identifier(id)?,
        title: label(name)?,
        chapters: count(total)?,
    })
}

type Statuses = &'static [(ReadingStatus, &'static str)];
fn decode(table: Statuses, status: &Value) -> Result<ReadingStatus> {
    table
        .iter()
        .find(|(_, code)| status == *code)
        .map(|(value, _)| *value)
        .ok_or(InvalidResponse)
}
fn encode(table: Statuses, status: ReadingStatus) -> Result<&'static str> {
    table
        .iter()
        .find(|(value, _)| *value == status)
        .map(|(_, code)| *code)
        .ok_or(Rejected)
}

pub(super) struct Entry {
    pub reading: Reading,
    id: Option<String>,
}

impl Entry {
    fn new(reading: Reading) -> Self {
        Self { reading, id: None }
    }
}

pub(super) fn verify(
    tracker: Tracker,
    mut token: Zeroizing<String>,
    origin: Option<String>,
) -> Result<Snapshot> {
    if !http::valid_token(&token) {
        return Err(Credentials);
    }
    let client = Client::new(tracker, &token, "", origin.as_deref())?;
    let (id, name) = match tracker {
        AniList => anilist::account(&client),
        MyAnimeList => mal::account(&client),
        Kitsu => kitsu::account(&client),
        MangaUpdates => manga::account(&client),
        MyNovelList => novel::account(&client),
    }?;
    if http::reflects_token(&token, &name) || http::reflects_token(&token, &id) {
        return Err(InvalidResponse);
    }
    Ok(Snapshot::new(
        tracker,
        std::mem::take(&mut token),
        origin,
        id,
        name,
    ))
}

pub(super) struct Client<'a> {
    tracker: Tracker,
    token: &'a str,
    user: &'a str,
    origin: String,
}

impl<'a> Client<'a> {
    fn new(tracker: Tracker, token: &'a str, user: &'a str, custom: Option<&str>) -> Result<Self> {
        let origin = match (host(tracker), custom) {
            (Some(fixed), None) => format!("https://{fixed}"),
            (None, Some(address)) => http::origin(address)?,
            _ => return Err(Rejected),
        };
        Ok(Self {
            tracker,
            token,
            user,
            origin,
        })
    }

    pub(super) fn for_account(snapshot: &'a Snapshot) -> Result<Self> {
        Self::new(
            snapshot.provider,
            &snapshot.token,
            &snapshot.id,
            snapshot.origin.as_deref(),
        )
    }

    fn request(&self, method: &'static str, path: &str) -> Result<Request<'a>> {
        Ok(Request::new(method, &self.origin, path)?.bearer(self.token))
    }

    pub(super) fn search(&self, query: &str) -> Result<Vec<TrackerTitle>> {
        let titles = match self.tracker {
            AniList => anilist::search(self, query),
            MyAnimeList => mal::search(self, query),
            Kitsu => kitsu::search(self, query),
            MangaUpdates => manga::search(self, query),
            MyNovelList => novel::search(self, query),
        }?;
        if titles.iter().any(|row| {
            http::reflects_token(self.token, &row.title)
                || http::reflects_token(self.token, &row.id)
        }) {
            return Err(InvalidResponse);
        }
        Ok(titles)
    }

    pub(super) fn lookup(&self, id: &str) -> Result<Option<Entry>> {
        if !valid_id(id) {
            return Err(Rejected);
        }
        match self.tracker {
            AniList => anilist::lookup(self, id),
            MyAnimeList => mal::lookup(self, id),
            Kitsu => kitsu::lookup(self, id),
            MangaUpdates => manga::lookup(self, id),
            MyNovelList => novel::lookup(self, id),
        }
    }

    pub(super) fn push(&self, id: &str, reading: Reading, previous: Option<&Entry>) -> Result<()> {
        if !valid_id(id) || !reading.valid(self.tracker) {
            return Err(Rejected);
        }
        match self.tracker {
            AniList => anilist::push(self, id, reading),
            MyAnimeList => mal::push(self, id, reading),
            Kitsu => kitsu::push(self, id, reading, previous),
            MangaUpdates => manga::push(self, id, reading, previous.is_some()),
            MyNovelList => novel::push(self, id, reading, previous.is_some()),
        }
    }
}
