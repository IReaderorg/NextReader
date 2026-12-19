//! Drive OAuth uses desktop loopback, S256 PKCE and optional manual entry.
use super::{BUSY, EXPIRED, INVALID, STORAGE};
use crate::data::oauth_callback::{self, Error, Listener, Pkce, Proof, Scope};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use url::Url;

const SCOPE: Scope = Scope::Drive;

pub(super) struct Start {
    pub url: String,
    pub digest: String,
    pub issued_at: i64,
}

fn public(error: Error) -> String {
    match error {
        Error::Unavailable => "drive.unavailable",
        Error::Invalid => INVALID,
        Error::Busy => BUSY,
        Error::Storage => STORAGE,
        Error::Callback => "drive.callback",
        Error::Expired => EXPIRED,
        Error::Pending => "drive.pending",
    }
    .into()
}

pub(super) fn start(db: &str, client_id: &str, reply: &str) -> Result<Start, String> {
    if cfg!(any(target_os = "android", target_os = "ios")) {
        return Err("drive.unavailable".into());
    }
    let mut url =
        Url::parse("https://accounts.google.com/o/oauth2/v2/auth").map_err(|_| INVALID)?;
    let issued_at = i64::try_from(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| STORAGE)?
            .as_millis(),
    )
    .map_err(|_| STORAGE)?;
    let listener = Listener {
        scope: SCOPE,
        port: 0,
        path: "/",
        lifetime: Duration::from_secs(5 * 60),
        pkce: Pkce::S256,
    };
    let attempt = oauth_callback::start(db, listener, reply).map_err(public)?;
    url.query_pairs_mut().extend_pairs([
        ("client_id", client_id),
        ("redirect_uri", &attempt.redirect),
        ("response_type", "code"),
        ("scope", "https://www.googleapis.com/auth/drive.appdata"),
        ("access_type", "offline"),
        ("state", &attempt.state),
        ("code_challenge", &attempt.challenge),
        ("code_challenge_method", "S256"),
    ]);
    Ok(Start {
        url: url.to_string(),
        digest: attempt.digest,
        issued_at,
    })
}

pub(super) fn forget(db: &str, except: Option<&str>) {
    oauth_callback::forget(db, SCOPE, except)
}

pub(super) fn cancel_attempt(db: &str, key: &str) {
    oauth_callback::cancel(db, SCOPE, key)
}

pub(super) fn take(db: &str, key: &str, callback: &str) -> Result<Option<Proof>, String> {
    oauth_callback::take(db, SCOPE, key, callback).map_err(public)
}

#[cfg(all(test, not(any(target_os = "android", target_os = "ios"))))]
mod tests {
    use super::*;
    #[test]
    fn pending_pkce_proof_is_bound_to_one_library_and_expires_before_reuse() {
        let db = "authorization-unit";
        let attempt = start(db, "client", "Return").expect("begin");
        assert!(take("other", &attempt.digest, "manual").is_err());
        assert!(matches!(take(db,&attempt.digest,""),Err(e) if e=="drive.pending"));
        let proof = take(db, &attempt.digest, "manual")
            .expect("manual code")
            .expect("allowed");
        assert_eq!(proof.verifier.len(), 43);
        assert!(take(db, &attempt.digest, "manual").is_err());
        let retry = start(db, "client", "Return").expect("begin");
        oauth_callback::expire(db, SCOPE, &retry.digest);
        assert!(matches!(take(db,&retry.digest,"manual"),Err(e) if e==EXPIRED));
        let cancelled = start(db, "client", "Return").expect("begin");
        cancel_attempt(db, &cancelled.digest);
        assert!(matches!(take(db,&cancelled.digest,"manual"),Err(e) if e==EXPIRED));
        forget(db, None);
    }
}
