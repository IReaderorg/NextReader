//! Grant material is single-use. Only the access token of a successfully
//! verified account reaches the encrypted snapshot.
use super::{
    Result,
    http::{self, Request},
    provider,
    storage::{self, Operation},
};
use crate::{
    data::oauth_callback::{self, Error, Listener, Pkce, Scope},
    domain::tracking::{
        TrackIssue, Tracker, TrackingAuthorization, TrackingMethod, TrackingSignIn,
    },
};
use TrackIssue::{Busy, Conflict, Credentials, Pending, Rejected, Stale, Storage, Unavailable};
use Tracker::{AniList, Kitsu, MyAnimeList, MyNovelList};
use serde_json::{Value, json};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use url::Url;
use zeroize::Zeroizing;

const PIN: &str = "https://anilist.co/api/v2/oauth/pin";
const MAL: &str = "https://myanimelist.net";
const MAL_PORT: u16 = 48652;
const MAL_PATH: &str = "/nextreader/mal";
const LIFETIME: Duration = Duration::from_secs(120);
const SCOPE: Scope = Scope::Tracking;

pub(super) fn registration(tracker: Tracker) -> (Option<String>, Option<String>) {
    match tracker {
        AniList => (
            Some("https://anilist.co/settings/developer".into()),
            Some(PIN.into()),
        ),
        MyAnimeList => (
            Some(format!("{MAL}/apiconfig")),
            Some(format!("http://127.0.0.1:{MAL_PORT}{MAL_PATH}")),
        ),
        _ => (None, None),
    }
}

fn valid_client(tracker: Tracker, id: &str) -> bool {
    !id.is_empty()
        && match tracker {
            AniList => id.len() <= 16 && id.bytes().all(|b| b.is_ascii_digit()),
            MyAnimeList => {
                id.len() <= 128
                    && id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
            }
            _ => false,
        }
}

fn access(mut reply: Value) -> Result<Zeroizing<String>> {
    if let Some(raw) = reply.get_mut("refresh_token")
        && let Value::String(value) = raw.take()
    {
        drop(Zeroizing::new(value));
    }
    let Value::String(token) = reply["access_token"].take() else {
        return Err(Credentials);
    };
    let token = Zeroizing::new(token);
    if !http::valid_token(&token) {
        return Err(Credentials);
    }
    Ok(token)
}

fn mal_token(fields: &[(&str, &str)]) -> Result<Zeroizing<String>> {
    access(Request::new("POST", MAL, "/v1/oauth2/token")?.form(fields)?)
}

fn kitsu_token(fields: &[(&str, &str)]) -> Result<Zeroizing<String>> {
    let host = provider::host(Kitsu).ok_or(Rejected)?;
    access(Request::new("POST", &format!("https://{host}"), "/api/oauth/token")?.form(fields)?)
}

fn grant(
    input: &TrackingSignIn,
    secret: &str,
    user: &str,
    code: &str,
) -> Result<Zeroizing<String>> {
    let client = input.client_id.trim();
    let password = secret;
    let secret = secret.trim();
    let user = user.trim();
    let code = code.trim();
    match input.method {
        TrackingMethod::Token if user.is_empty() && code.is_empty() && client.is_empty() => {
            if !http::valid_token(secret) {
                return Err(Credentials);
            }
            Ok(Zeroizing::new(secret.to_owned()))
        }
        TrackingMethod::KitsuPassword
            if input.tracker == Kitsu && client.is_empty() && code.is_empty() =>
        {
            if user.is_empty() || user.len() > 1024 || password.is_empty() || password.len() > 8192
            {
                return Err(Credentials);
            }
            kitsu_token(&[
                ("grant_type", "password"),
                ("username", user),
                ("password", password),
            ])
        }
        TrackingMethod::AniListCode if input.tracker == AniList && user.is_empty() => {
            if !valid_client(AniList, client)
                || !http::valid_token(code)
                || secret.is_empty()
                || secret.len() > 8192
            {
                return Err(Credentials);
            }
            access(
                Request::new("POST", "https://anilist.co", "/api/v2/oauth/token")?.json(json!({
                    "grant_type":"authorization_code","client_id":client,"client_secret":secret,
                    "redirect_uri":PIN,"code":code
                }))?,
            )
        }
        TrackingMethod::Refresh if user.is_empty() && code.is_empty() => {
            if !http::valid_token(secret) {
                return Err(Credentials);
            }
            let fields = [("grant_type", "refresh_token"), ("refresh_token", secret)];
            match input.tracker {
                MyAnimeList if valid_client(MyAnimeList, client) => {
                    mal_token(&[("client_id", client), fields[0], fields[1]])
                }
                Kitsu if client.is_empty() => kitsu_token(&fields),
                MyAnimeList => Err(Credentials),
                _ => Err(Rejected),
            }
        }
        _ => Err(Rejected),
    }
}

pub(super) fn connect(db: &str, mut input: TrackingSignIn) -> Result<()> {
    let secret = Zeroizing::new(std::mem::take(&mut input.secret));
    let username = Zeroizing::new(std::mem::take(&mut input.username));
    let code = Zeroizing::new(std::mem::take(&mut input.code));
    if (input.tracker == MyNovelList) != input.origin.is_some()
        || input.replace_revision.is_some() && input.method != TrackingMethod::Refresh
    {
        return Err(Rejected);
    }
    let origin = input.origin.as_deref().map(http::origin).transpose()?;
    if origin != input.origin {
        return Err(Rejected);
    }
    let (operation, row) = Operation::begin(db, input.tracker, input.replace_revision.as_deref())?;
    let old = row.snapshot?;
    if old.is_some() && input.replace_revision.is_none() {
        return Err(Conflict);
    }
    if old.is_none() && input.replace_revision.is_some() {
        return Err(Stale);
    }
    let token = grant(&input, &secret, &username, &code)?;
    operation.current()?;
    let account = provider::verify(input.tracker, token, origin)?;
    if let Some(mut existing) = old {
        existing.replace_account(account)?;
        operation.save(Some(&existing))
    } else {
        operation.save(Some(&account))
    }
}

// MyAnimeList requires one fixed registered loopback port per device.
// Retain the reservation through the exchange so cancellation can still
// prevent a slow identity check from signing the user in.
struct Attempt {
    db: String,
    id: String,
    revision: String,
    client: String,
    deadline: Instant,
    exchanging: bool,
}

impl Attempt {
    fn matches(&self, db: &str, id: &str) -> bool {
        self.db == db && self.id == id && self.deadline > Instant::now()
    }
}

static MAL_ATTEMPT: Mutex<Option<Attempt>> = Mutex::new(None);

fn issue(error: Error) -> TrackIssue {
    match error {
        Error::Unavailable => Unavailable,
        Error::Invalid => Rejected,
        Error::Busy => Busy,
        Error::Storage => Storage,
        Error::Callback => Credentials,
        Error::Expired => Stale,
        Error::Pending => Pending,
    }
}

pub(super) fn authorize(
    db: &str,
    tracker: Tracker,
    client: &str,
    reply: &str,
) -> Result<TrackingAuthorization> {
    let client = client.trim();
    if !valid_client(tracker, client) {
        return Err(Rejected);
    }
    let row = storage::read(db, tracker)?;
    if row.snapshot?.is_some() {
        return Err(Conflict);
    }
    if tracker == AniList {
        let mut url =
            Url::parse("https://anilist.co/api/v2/oauth/authorize").map_err(|_| Rejected)?;
        url.query_pairs_mut()
            .extend_pairs([("client_id", client), ("response_type", "token")]);
        return Ok(TrackingAuthorization {
            url: url.into(),
            attempt_id: None,
        });
    }
    let mut url = Url::parse(&format!("{MAL}/v1/oauth2/authorize")).map_err(|_| Rejected)?;
    let mut pending = MAL_ATTEMPT.lock().map_err(|_| Storage)?;
    if let Some(active) = pending.as_ref() {
        if active.deadline > Instant::now() {
            return Err(Busy);
        }
        oauth_callback::cancel(&active.db, SCOPE, &active.id);
    }
    let listener = Listener {
        scope: SCOPE,
        port: MAL_PORT,
        path: MAL_PATH,
        lifetime: LIFETIME,
        pkce: Pkce::Plain,
    };
    let attempt = oauth_callback::start(db, listener, reply).map_err(issue)?;
    url.query_pairs_mut().extend_pairs([
        ("response_type", "code"),
        ("client_id", client),
        ("state", &attempt.state),
        ("code_challenge", &attempt.challenge),
        ("code_challenge_method", "plain"),
        ("redirect_uri", &attempt.redirect),
    ]);
    *pending = Some(Attempt {
        db: db.into(),
        id: attempt.digest.clone(),
        revision: row.revision,
        client: client.into(),
        deadline: Instant::now() + LIFETIME,
        exchanging: false,
    });
    Ok(TrackingAuthorization {
        url: url.into(),
        attempt_id: Some(attempt.digest),
    })
}

pub(super) fn cancel(db: &str, id: &str) -> Result<()> {
    let mut pending = MAL_ATTEMPT.lock().map_err(|_| Storage)?;
    if pending.as_ref().is_some_and(|p| p.db == db && p.id == id) {
        oauth_callback::cancel(db, SCOPE, id);
        *pending = None;
    }
    Ok(())
}

pub(super) fn finish(db: &str, id: &str) -> Result<()> {
    let (proof, client, revision) = {
        let mut pending = MAL_ATTEMPT.lock().map_err(|_| Storage)?;
        let attempt = pending
            .as_mut()
            .filter(|p| p.matches(db, id))
            .ok_or(Stale)?;
        if attempt.exchanging {
            return Err(Busy);
        }
        match oauth_callback::take(db, SCOPE, id, "") {
            Ok(Some(proof)) => {
                attempt.exchanging = true;
                (proof, attempt.client.clone(), attempt.revision.clone())
            }
            Err(Error::Pending) => return Err(Pending),
            outcome => {
                *pending = None;
                return Err(outcome.err().map(issue).unwrap_or(Credentials));
            }
        }
    };
    let exchange = || {
        let (operation, row) = Operation::begin(db, MyAnimeList, Some(&revision))?;
        if row.snapshot?.is_some() {
            return Err(Conflict);
        }
        let token = mal_token(&[
            ("client_id", &client),
            ("code", &proof.code),
            ("code_verifier", &proof.verifier),
            ("grant_type", "authorization_code"),
            ("redirect_uri", &proof.redirect),
        ])?;
        if !MAL_ATTEMPT
            .lock()
            .map_err(|_| Storage)?
            .as_ref()
            .is_some_and(|p| p.matches(db, id))
        {
            return Err(Stale);
        }
        operation.current()?;
        let account = provider::verify(MyAnimeList, token, None)?;
        let pending = MAL_ATTEMPT.lock().map_err(|_| Storage)?;
        if !pending.as_ref().is_some_and(|p| p.matches(db, id)) {
            return Err(Stale);
        }
        operation.save(Some(&account))
    };
    let result = exchange();
    cancel(db, id)?;
    result
}
