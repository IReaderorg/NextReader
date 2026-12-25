//! Fixed Supabase destinations and request shapes. The UI cannot choose
//! REST paths, query operators, bearer tokens or anonymous access policy.
use super::{
    session::{self, Session, Vault},
    *,
};
use crate::{
    data::{service_http, sync_config},
    domain::sync_config::{SyncConnections, SyncProjectInput},
};
use Role::{Analytics, Auth, Badges, BookReviews, ChapterReviews, Library};
use url::Url;
use zeroize::Zeroizing;

mod query;
pub(super) use query::Select;

fn exact_count(range: Option<&str>) -> Result<usize> {
    // The request limits the selected range to a single row. An unknown
    // total ("*") is not evidence that the viewer is first.
    let (page, raw) = range.and_then(|s| s.split_once('/')).ok_or(INVALID)?;
    if raw.is_empty() || !raw.bytes().all(|b| b.is_ascii_digit()) {
        return Err(INVALID.into());
    }
    let count = raw.parse::<usize>().map_err(|_| INVALID)?;
    if count as u64 > 9_007_199_254_740_991 || page != if count == 0 { "*" } else { "0-0" } {
        return Err(INVALID.into());
    }
    Ok(count)
}

#[test]
fn exact_position_requires_a_single_valid_range_and_total() {
    assert_eq!(exact_count(Some("*/0")).expect("parse exact count"), 0);
    assert_eq!(
        exact_count(Some("0-0/1234")).expect("parse exact count"),
        1234
    );
    for invalid in [
        None,
        Some("0-0/*"),
        Some("0-0/0"),
        Some("*/42"),
        Some("0-3/15"),
        Some("0-0/-1"),
        Some("0-0/9007199254740992"),
        Some("0-0/4,0-0/5"),
    ] {
        assert!(exact_count(invalid).is_err());
    }
}

#[derive(Clone, Copy)]
pub(super) struct Route {
    role: Role,
    path: &'static str,
    public_read: bool,
}
impl Route {
    const fn new(role: Role, path: &'static str, public_read: bool) -> Self {
        Self {
            role,
            path,
            public_read,
        }
    }
}

pub(super) const USERS: Route = Route::new(Auth, "users", false);
pub(super) const USER_TITLES: Route = Route::new(Auth, "user_titles", false);
pub(super) const TITLE_PURCHASE: Route = Route::new(Auth, "rpc/nextreader_title_purchase", false);
pub(super) const FOLLOWS: Route = Route::new(Auth, "user_follows", false);
pub(super) const READING_ACTIVITY: Route = Route::new(Auth, "reading_activity", false);
pub(super) const COMMENTS: Route = Route::new(Auth, "profile_comments", false);
pub(super) const USER_BADGES: Route = Route::new(Badges, "user_badges", false);
pub(super) const BADGES: Route = Route::new(Badges, "badges", true);
pub(super) const PROOFS: Route = Route::new(Badges, "payment_proofs", false);
pub(super) const TRANSACTIONS: Route = Route::new(Auth, "spirit_stone_transactions", false);
pub(super) const DEVELOPER: Route = Route::new(Auth, "developer_plugins", false);
pub(super) const LEADERBOARD: Route = Route::new(Analytics, "leaderboard", true);
pub(super) const ANNOUNCEMENTS: Route = Route::new(Analytics, "community_announcements", true);
pub(super) const BOOKS: Route = Route::new(Analytics, "community_books", true);
pub(super) const CHAPTERS: Route = Route::new(Analytics, "community_chapters", true);
pub(super) const ART: Route = Route::new(Library, "character_art", true);
pub(super) const ART_REPORTS: Route = Route::new(Library, "character_art_reports", false);
pub(super) const LIKES: Route = Route::new(Library, "character_art_likes", false);
pub(super) const BOOK_REVIEWS: Route = Route::new(BookReviews, "book_reviews", true);
pub(super) const CHAPTER_REVIEWS: Route = Route::new(ChapterReviews, "chapter_reviews", true);
pub(super) const PUBLIC_TERMS: Route = Route::new(Auth, "community_glossaries", true);
pub(super) const TERMS: Route = Route::new(Auth, "glossary_entries", false);
pub(super) const DEFINITIONS: Route = Route::new(Auth, "achievement_definitions", true);
pub(super) const ACHIEVEMENTS: Route = Route::new(Auth, "user_achievements", false);

pub(super) const GET_BADGES: Route = Route::new(Badges, "rpc/get_user_badges", false);
pub(super) const IS_ADMIN: Route = Route::new(Auth, "rpc/is_user_admin", false);
pub(super) const DONOR_RANK: Route = Route::new(Analytics, "rpc/get_user_donation_rank", false);
pub(super) const DONOR_BADGES: Route = Route::new(Analytics, "rpc/get_user_donation_badges", false);
pub(super) const DONATIONS: Route = Route::new(Analytics, "rpc/get_donation_leaderboard", true);
pub(super) const SYNC_STATS: Route = Route::new(Auth, "rpc/sync_reading_stats", false);
pub(super) const RATE: Route = Route::new(Analytics, "rpc/rate_chapter", false);
pub(super) const LIKE: Route = Route::new(Library, "rpc/increment_art_likes", false);
pub(super) const UNLIKE: Route = Route::new(Library, "rpc/decrement_art_likes", false);
pub(super) const CHECK_IN: Route = Route::new(Auth, "rpc/checkin_daily", false);
pub(super) const SPEND: Route = Route::new(Auth, "rpc/spend_stones", false);
pub(super) const GRANT: Route = Route::new(Badges, "rpc/grant_badge_to_user", false);
pub(super) const ADMIN_USERS: Route = Route::new(Auth, "rpc/admin_get_all_users", false);
pub(super) const ASSIGN: Route = Route::new(Badges, "rpc/admin_assign_badge_to_user", false);
pub(super) const EVALUATE: Route = Route::new(Auth, "rpc/evaluate_achievements", false);

const REQUEST: Duration = Duration::from_secs(15);
pub(super) const CATALOG_TIMEOUT: Duration = REQUEST;

pub(super) struct Client<'db> {
    pub db: &'db str,
    pub config: SyncConnections,
    pub vault: Option<Vault>,
    deadline: Instant,
}

impl<'db> Client<'db> {
    pub fn new(db: &'db str) -> Result<Self> {
        let config = sync_config::connections(db, None).map_err(config_error)?;
        Ok(Self {
            db,
            config,
            vault: None,
            deadline: Instant::now() + Duration::from_secs(45),
        })
    }

    pub fn public(db: &'db str, role: Role) -> Result<Self> {
        Self::public_with_refresh(db, role, true)
    }

    pub fn public_with_refresh(db: &'db str, role: Role, refresh: bool) -> Result<Self> {
        let mut client = Self::new(db)?;
        client.endpoint(role, true)?;
        if client.has_auth()
            && let Err(error) = client.prepare(refresh && client.accepts(role))
        {
            if error != STORAGE {
                return Err(error);
            }
            // Public routes can use the project's anonymous key when the
            // vault is locked. Still verify the configuration independently.
            client.vault = None;
            client.current()?;
        }
        Ok(client)
    }

    pub fn signed(db: &'db str, role: Role) -> Result<Self> {
        let mut client = Self::new(db)?;
        client.endpoint(role, false)?;
        client.prepare(true)?;
        client.user()?;
        Ok(client)
    }

    pub fn has_auth(&self) -> bool {
        self.config.projects.iter().any(|p| p.project == Auth)
    }
    pub fn accepts(&self, role: Role) -> bool {
        self.config.session_projects.contains(&role)
    }
    pub fn endpoint(&self, role: Role, public: bool) -> Result<&SyncProjectInput> {
        let endpoint = self
            .config
            .projects
            .iter()
            .find(|p| p.project == role)
            .ok_or(UNCONFIGURED)?;
        if !public && !self.accepts(role) {
            return Err(ORIGIN.into());
        }
        Ok(endpoint)
    }

    pub fn prepare(&mut self, refresh: bool) -> Result<()> {
        self.vault = Some(Vault::load(self)?);
        if self
            .vault
            .as_ref()
            .and_then(|v| v.session.as_ref())
            .is_some_and(Session::expiring)
        {
            match if refresh {
                session::refresh(self)
            } else {
                Ok(None)
            } {
                Ok(Some(value)) => self.vault = Some(value),
                result => {
                    if let Some(vault) = self.vault.as_mut() {
                        vault.session = None;
                        vault.issue = result.err();
                    }
                }
            }
        }
        Ok(())
    }

    pub fn session(&self) -> Option<&Session> {
        self.vault.as_ref()?.session.as_ref()
    }
    pub fn user(&self) -> Result<&str> {
        self.session().map(|s| s.user_id.as_str()).ok_or_else(|| {
            self.vault
                .as_ref()
                .and_then(|v| v.issue.clone())
                .unwrap_or_else(|| SIGNED_OUT.into())
        })
    }

    fn remaining(&self, timeout: Duration) -> Result<Duration> {
        self.deadline
            .checked_duration_since(Instant::now())
            .map(|r| r.min(timeout))
            .ok_or_else(|| TIMEOUT.into())
    }

    /// This path is only for the public widget, catalog or approved artwork.
    /// No account or project headers are attached, including for same-origin URLs.
    pub fn external(&self, url: &str, max: usize, timeout: Duration) -> Result<Vec<u8>> {
        self.current()?;
        let (status, bytes) =
            service_http::send_bytes_timeout("GET", url, &[], None, max, self.remaining(timeout)?)
                .map_err(network)?;
        self.current()?;
        success(status)?;
        Ok(bytes)
    }

    pub fn auth(
        &self,
        action: AuthAction,
        body: Option<Value>,
        token: Option<&str>,
    ) -> Result<(u16, Value)> {
        let auth = self.endpoint(Auth, false)?;
        self.current()?;
        let timeout = self.remaining(action.timeout())?;
        let reply = project_request(auth, action, body, token, timeout);
        self.current()?;
        reply
    }

    pub(super) fn reader_count(&self, above: Option<i64>) -> Result<usize> {
        let mut query = vec![
            ("select", "total_reading_time_minutes".to_owned()),
            ("limit", "1".into()),
        ];
        if let Some(minutes) = above {
            query.push(("total_reading_time_minutes", format!("gt.{minutes}")));
        }
        self.rest(LEADERBOARD, "HEAD", &query, None, Some("count=exact"))?
            .as_u64()
            .and_then(|value| usize::try_from(value).ok())
            .ok_or_else(|| INVALID.into())
    }

    fn rest(
        &self,
        route: Route,
        method: &str,
        query: &[(&str, String)],
        body: Option<Value>,
        prefer: Option<&str>,
    ) -> Result<Value> {
        let public = route.public_read && (method == "GET" || route.path.starts_with("rpc/"));
        let target = self.endpoint(route.role, public)?;
        let mut url =
            Url::parse(&format!("{}/rest/v1/{}", target.url, route.path)).map_err(|_| ORIGIN)?;
        if !query.is_empty() {
            url.query_pairs_mut()
                .extend_pairs(query.iter().map(|(key, value)| (*key, value.as_str())));
        }
        let token = self.session().filter(|_| self.accepts(route.role));
        if !public && token.is_none() {
            return Err(SIGNED_OUT.into());
        }
        let bearer = token.map_or(target.anon_key.as_str(), |v| v.access_token.as_str());
        let authorization = Zeroizing::new(format!("Bearer {bearer}"));
        let mut headers = vec![
            ("apikey", target.anon_key.as_str()),
            ("Authorization", authorization.as_str()),
            ("Content-Type", "application/json"),
            ("Accept", "application/json"),
        ];
        if let Some(prefer) = prefer {
            headers.push(("Prefer", prefer))
        }
        let batch_write = prefer.is_some() && body.as_ref().is_some_and(Value::is_array);
        self.current()?;
        if method == "HEAD" {
            let (status, range) =
                service_http::project_head_range(url.as_str(), &headers, self.remaining(REQUEST)?)
                    .map_err(network)?;
            self.current()?;
            success(status)?;
            return Ok(Value::from(exact_count(range.as_deref())?));
        }
        let (status, bytes) = service_http::send_project_bytes(
            method,
            url.as_str(),
            &headers,
            encode(body)?,
            MAX_RESPONSE,
            self.remaining(REQUEST)?,
        )
        .map_err(network)?;
        let bytes = Zeroizing::new(bytes);
        // A successful batch cannot be undone if the project or account was
        // changed while awaiting its response. Never replay it automatically.
        if let Err(error) = self.current() {
            return Err(if batch_write && (200..=299).contains(&status) {
                PARTIAL.into()
            } else {
                error
            });
        }
        success(status)?;
        if prefer.is_some_and(|s| s.ends_with("return=minimal")) || method == "DELETE" {
            return Ok(Value::Null);
        }
        let data = decode(&bytes)?;
        if reflected(
            &data,
            &[
                Some(&target.anon_key),
                token.map(|s| s.access_token.as_str()),
                token.map(|s| s.refresh_token.as_str()),
            ],
        ) {
            return Err(INVALID.into());
        }
        Ok(data)
    }

    pub fn rpc(&self, route: Route, params: Value) -> Result<Value> {
        self.rest(route, "POST", &[], Some(params), None)
    }

    pub fn insert(
        &self,
        route: Route,
        data: Value,
        conflict: Option<&'static str>,
        returning: bool,
    ) -> Result<Value> {
        let mut query = Vec::new();
        if let Some(key) = conflict {
            query.push(("on_conflict", key.to_owned()))
        }
        let prefer = match (conflict, returning) {
            (Some(_), true) => "resolution=merge-duplicates,return=representation",
            (Some(_), false) => "resolution=merge-duplicates,return=minimal",
            (None, true) => "return=representation",
            (None, false) => "return=minimal",
        };
        self.rest(route, "POST", &query, Some(data), Some(prefer))
    }

    pub fn patch_title(&self, title: &str, active: bool) -> Result<Value> {
        self.rest(
            USER_TITLES,
            "PATCH",
            &[
                ("user_id", format!("eq.{}", self.user()?)),
                ("title_id", format!("eq.{title}")),
                (
                    "is_active",
                    if active { "not.is.true" } else { "is.true" }.into(),
                ),
                ("select", "user_id,title_id,is_active".into()),
            ],
            Some(json!({"is_active":active})),
            Some("return=representation"),
        )
    }

    pub fn patch_profile(&self, data: Value) -> Result<()> {
        self.rest(
            USERS,
            "PATCH",
            &[("id", format!("eq.{}", self.user()?))],
            Some(data),
            Some("return=minimal"),
        )?;
        Ok(())
    }

    // Let the server check and transition the row in a single statement.
    // A competing reviewer may already have decided this submission.
    pub fn review_pending(&self, route: Route, id: &str, data: Value) -> Result<Value> {
        self.rest(
            route,
            "PATCH",
            &[("id", format!("eq.{id}")), ("status", "eq.PENDING".into())],
            Some(data),
            Some("return=representation"),
        )
    }

    pub fn unlike(&self, art_id: &str) -> Result<()> {
        self.rest(
            LIKES,
            "DELETE",
            &[
                ("art_id", format!("eq.{art_id}")),
                ("user_id", format!("eq.{}", self.user()?)),
            ],
            None,
            None,
        )?;
        Ok(())
    }
}

pub(super) fn project_request(
    auth: &SyncProjectInput,
    action: AuthAction,
    body: Option<Value>,
    token: Option<&str>,
    timeout: Duration,
) -> Result<(u16, Value)> {
    let url = format!("{}/auth/v1/{}", auth.url, action.path());
    let access = token.map(|token| Zeroizing::new(format!("Bearer {token}")));
    let mut headers = vec![
        ("apikey", auth.anon_key.as_str()),
        ("Content-Type", "application/json"),
    ];
    if let Some(value) = &access {
        headers.push(("Authorization", value.as_str()))
    }
    let method = match action {
        AuthAction::ChangePassword => "PUT",
        _ => "POST",
    };
    let (status, bytes) = service_http::send_project_bytes(
        method,
        &url,
        &headers,
        encode(body)?,
        128 * 1024,
        timeout,
    )
    .map_err(network)?;
    let bytes = Zeroizing::new(bytes);
    if !matches!(action, AuthAction::Refresh) {
        success(status)?
    }
    if matches!(action, AuthAction::Logout | AuthAction::Recover) {
        return Ok((status, Value::Null));
    }
    Ok((status, decode(&bytes)?))
}

pub(super) enum AuthAction {
    Login,
    Signup,
    Refresh,
    Logout,
    Recover,
    ChangePassword,
}
impl AuthAction {
    fn path(&self) -> &'static str {
        match self {
            Self::Login => "token?grant_type=password",
            Self::Signup => "signup",
            Self::Refresh => "token?grant_type=refresh_token",
            Self::Logout => "logout",
            Self::Recover => "recover",
            Self::ChangePassword => "user",
        }
    }
    fn timeout(&self) -> Duration {
        match self {
            Self::Refresh => Duration::from_secs(12),
            Self::Logout => Duration::from_secs(8),
            _ => REQUEST,
        }
    }
}

fn encode(body: Option<Value>) -> Result<Option<Vec<u8>>> {
    let encoded = body
        .map(|value| serde_json::to_vec(&value))
        .transpose()
        .map_err(|_| REJECTED)?;
    if encoded.as_ref().is_some_and(|b| b.len() > MAX_REQUEST) {
        return Err(LIMIT.into());
    }
    Ok(encoded)
}

pub(super) fn decode(bytes: &[u8]) -> Result<Value> {
    if bytes.iter().all(u8::is_ascii_whitespace) {
        return Ok(Value::Null);
    }
    serde_json::from_slice(bytes).map_err(|_| INVALID.into())
}

fn reflected(value: &Value, secrets: &[Option<&str>]) -> bool {
    match value {
        Value::Array(values) => values.iter().any(|v| reflected(v, secrets)),
        Value::Object(map) => map.values().any(|v| reflected(v, secrets)),
        Value::String(text) => secrets
            .iter()
            .flatten()
            .any(|s| s.len() >= 8 && text.contains(*s)),
        _ => false,
    }
}

pub(super) fn success(status: u16) -> Result<()> {
    match status {
        200..=299 => Ok(()),
        401 => Err(CREDENTIALS.into()),
        403 => Err("community.forbidden".into()),
        404 => Err(ABSENT.into()),
        408 => Err(TIMEOUT.into()),
        409 => Err("community.conflict".into()),
        429 => Err(BUSY.into()),
        400..=499 => Err(REJECTED.into()),
        _ => Err(UNAVAILABLE.into()),
    }
}

fn network(error: String) -> String {
    match error.as_str() {
        "service.limit" => LIMIT,
        "service.timeout" => TIMEOUT,
        "service.invalid" => ORIGIN,
        _ => UNAVAILABLE,
    }
    .into()
}
