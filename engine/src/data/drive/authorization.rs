//! Desktop OAuth handoff. All libraries share one bounded loopback worker.
//! The database holds only a digest and expiry timestamp. The code verifier
//! and any callback result disappear on cancellation, expiry or process exit.
use super::{BUSY, EXPIRED, INVALID, STORAGE, URL_SAFE_NO_PAD, digest, random_id, visible_ascii};
use base64::Engine as _;
use sha2::{Digest, Sha256};
use std::{
    io::{Read, Write},
    net::{Ipv4Addr, TcpListener, TcpStream},
    sync::Mutex,
    thread,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use url::Url;
use zeroize::Zeroizing;

const CALLBACK: &str = "drive.callback";
const LIFETIME: Duration = Duration::from_secs(5 * 60);
const MAX_ATTEMPTS: usize = 8;
const MAX_QUERY: usize = 8192;

pub(super) struct Start {
    pub url: String,
    pub digest: String,
    pub issued_at: i64,
}

pub(super) struct Proof {
    pub code: Zeroizing<String>,
    pub redirect: String,
    pub verifier: Zeroizing<String>,
}

enum Reply {
    Denied,
    Code(Zeroizing<String>),
}

struct Attempt {
    db: String,
    digest: String,
    redirect: String,
    verifier: Zeroizing<String>,
    message: String,
    deadline: Instant,
    listener: Option<TcpListener>,
    result: Option<Reply>,
    requests: u32,
}

struct Pending {
    active: Vec<Attempt>,
    running: bool,
}

static PENDING: Mutex<Pending> = Mutex::new(Pending {
    active: Vec::new(),
    running: false,
});

pub(super) fn start(db: &str, client_id: &str, reply: &str) -> Result<Start, String> {
    if cfg!(any(target_os = "android", target_os = "ios")) {
        return Err("drive.unavailable".into());
    }
    if reply.trim().is_empty() || reply.len() > 2048 || reply.contains('\0') {
        return Err(INVALID.into());
    }
    let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).map_err(|_| "drive.unavailable")?;
    listener.set_nonblocking(true).map_err(|_| STORAGE)?;
    let redirect = format!("http://{}/", listener.local_addr().map_err(|_| STORAGE)?);
    let state = random_id()?;
    let key = digest(&state);
    let verifier = Zeroizing::new(random_id()?);
    let challenge = URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()));
    let mut url =
        Url::parse("https://accounts.google.com/o/oauth2/v2/auth").map_err(|_| INVALID)?;
    url.query_pairs_mut().extend_pairs([
        ("client_id", client_id),
        ("redirect_uri", &redirect),
        ("response_type", "code"),
        ("scope", "https://www.googleapis.com/auth/drive.appdata"),
        ("access_type", "offline"),
        ("state", &state),
        ("code_challenge", &challenge),
        ("code_challenge_method", "S256"),
    ]);
    let issued_at = i64::try_from(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map_err(|_| STORAGE)?
            .as_millis(),
    )
    .map_err(|_| STORAGE)?;
    let mut pending = PENDING.lock().map_err(|_| STORAGE)?;
    if pending.active.len() >= MAX_ATTEMPTS {
        return Err(BUSY.into());
    }
    if !pending.running {
        thread::Builder::new()
            .name("drive-callback".into())
            .spawn(listen)
            .map_err(|_| STORAGE)?;
        pending.running = true;
    }
    pending.active.push(Attempt {
        db: db.to_owned(),
        digest: key.clone(),
        redirect,
        verifier,
        message: reply.to_owned(),
        deadline: Instant::now() + LIFETIME,
        listener: Some(listener),
        result: None,
        requests: 0,
    });
    Ok(Start {
        url: url.to_string(),
        digest: key,
        issued_at,
    })
}

pub(super) fn forget(db: &str, except: Option<&str>) {
    if let Ok(mut pending) = PENDING.lock() {
        pending
            .active
            .retain(|flow| flow.db != db || except == Some(&flow.digest));
    }
}

pub(super) fn cancel_attempt(db: &str, key: &str) {
    if let Ok(mut pending) = PENDING.lock() {
        pending
            .active
            .retain(|flow| flow.db != db || flow.digest != key);
    }
}

fn parse_query(query: &str, expected: &str) -> Result<Reply, String> {
    if query.len() > MAX_QUERY || query.contains('#') || !query.is_ascii() {
        return Err(CALLBACK.into());
    }
    let (mut state, mut code, mut denied) = (None, None, false);
    for (key, value) in url::form_urlencoded::parse(query.as_bytes()) {
        match key.as_ref() {
            "state" if state.is_none() => state = Some(value),
            "code" if code.is_none() => code = Some(value),
            "error" if !denied && !value.is_empty() => denied = true,
            "code" | "state" | "error" => return Err(CALLBACK.into()),
            _ => {}
        }
    }
    if !state.is_some_and(|value| digest(&value) == expected) {
        return Err(CALLBACK.into());
    }
    match (code, denied) {
        (Some(value), false) if visible_ascii(&value, 4096) => {
            Ok(Reply::Code(Zeroizing::new(value.into_owned())))
        }
        (None, true) => Ok(Reply::Denied),
        _ => Err(CALLBACK.into()),
    }
}

pub(super) fn take(db: &str, key: &str, callback: &str) -> Result<Option<Proof>, String> {
    let mut pending = PENDING.lock().map_err(|_| STORAGE)?;
    let index = pending
        .active
        .iter()
        .position(|a| a.db == db && a.digest == key && a.deadline > Instant::now())
        .ok_or(EXPIRED)?;
    let flow = &mut pending.active[index];
    let result = if matches!(flow.result, Some(Reply::Denied)) {
        // A provider denial is final for this attempt, even if another
        // client has an old copy of an authorization code.
        Reply::Denied
    } else if callback.is_empty() {
        flow.result.take().ok_or("drive.pending")?
    } else if let Some(query) = callback
        .strip_prefix(&flow.redirect)
        .and_then(|rest| rest.strip_prefix('?'))
    {
        parse_query(query, key)?
    } else if visible_ascii(callback, 4096) && !callback.contains([':', '?', '#', '&', '%', '\\']) {
        // Manual entry still requires the current, unexpired PKCE verifier.
        Reply::Code(Zeroizing::new(callback.to_owned()))
    } else {
        return Err(CALLBACK.into());
    };
    let attempt = pending.active.swap_remove(index);
    match result {
        Reply::Denied => Ok(None),
        Reply::Code(code) => Ok(Some(Proof {
            code,
            redirect: attempt.redirect,
            verifier: attempt.verifier,
        })),
    }
}

fn listen() {
    loop {
        let incoming = {
            let Ok(mut pending) = PENDING.lock() else {
                return;
            };
            pending.active.retain(|flow| flow.deadline > Instant::now());
            if pending.active.is_empty() {
                pending.running = false;
                return;
            }
            pending.active.iter_mut().find_map(|attempt| {
                let (socket, addr) = attempt.listener.as_ref()?.accept().ok()?;
                if !addr.ip().is_loopback() {
                    return None;
                }
                attempt.requests += 1;
                if attempt.requests >= 32 {
                    attempt.listener = None;
                }
                Some((socket, attempt.digest.clone()))
            })
        };
        if let Some((mut stream, key)) = incoming {
            let message = receive(&mut stream, &key);
            let (status, body) = match message {
                Some(value) => ("200 OK", value),
                None => ("400 Bad Request", String::new()),
            };
            if stream
                .set_write_timeout(Some(Duration::from_millis(750)))
                .is_ok()
            {
                let _ = write!(
                    stream,
                    "HTTP/1.1 {status}\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Security-Policy: default-src 'none'\r\nX-Content-Type-Options: nosniff\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
            }
        } else {
            thread::sleep(Duration::from_millis(100));
        }
    }
}

fn receive(stream: &mut TcpStream, key: &str) -> Option<String> {
    let host = stream.local_addr().ok()?.to_string();
    stream.set_nonblocking(false).ok()?;
    stream
        .set_read_timeout(Some(Duration::from_millis(750)))
        .ok()?;
    let deadline = Instant::now() + Duration::from_secs(2);
    let mut request = Zeroizing::new(vec![0; 16 * 1024]);
    let mut size = 0;
    loop {
        let count = stream.read(&mut request[size..]).ok()?;
        size += count;
        if count == 0 || Instant::now() >= deadline {
            return None;
        }
        if request[..size].ends_with(b"\r\n\r\n") {
            break;
        }
    }
    let mut lines = std::str::from_utf8(&request[..size]).ok()?.split("\r\n");
    let query = lines
        .next()?
        .strip_prefix("GET /?")?
        .strip_suffix(" HTTP/1.1")?;
    let mut checked = false;
    for line in lines.take_while(|s| !s.is_empty()) {
        let (name, value) = line.split_once(':')?;
        if name.eq_ignore_ascii_case("Host") {
            if checked || value.trim() != host {
                return None;
            }
            checked = true;
        }
    }
    if !checked {
        return None;
    }
    let result = parse_query(query, key).ok()?;
    let mut pending = PENDING.lock().ok()?;
    let flow = pending
        .active
        .iter_mut()
        .find(|a| a.digest == key && a.deadline > Instant::now() && a.result.is_none())?;
    flow.result = Some(result);
    flow.listener = None;
    Some(flow.message.clone())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn callback_state_must_be_unique_current_and_present_even_on_denial() {
        let digest = digest("right");
        for raw in [
            "code=test",
            "state=right",
            "code=test&state=wrong",
            "error=denied",
            "code=one&code=two&state=right",
            "state=right&state=wrong&code=test",
            "state=right&error=denied&code=one",
            "state=right&code=%0a",
            "state=right&code=one#hidden",
            "state=wrong&error=denied",
        ] {
            assert!(parse_query(raw, &digest).is_err(), "{raw}");
        }
        assert!(matches!(
            parse_query("state=right&error=access_denied", &digest),
            Ok(Reply::Denied)
        ));
        assert!(matches!(
            parse_query("scope=drive&code=4%2Ftest&state=right", &digest),
            Ok(Reply::Code(_))
        ));
    }

    #[cfg(not(any(target_os = "android", target_os = "ios")))]
    #[test]
    fn pending_pkce_proof_is_bound_to_one_library_and_expires_before_reuse() {
        let db = "authorization-unit";
        let attempt = start(db, "client", "Return").expect("begin");
        assert!(take("other", &attempt.digest, "manual").is_err());
        let proof = take(db, &attempt.digest, "manual")
            .expect("manual code")
            .expect("allowed");
        assert_eq!(proof.verifier.len(), 43);
        assert!(take(db, &attempt.digest, "manual").is_err());
        let retry = start(db, "client", "Return").expect("begin");
        {
            let mut pending = PENDING.lock().expect("pending");
            let attempt = pending
                .active
                .iter_mut()
                .find(|flow| flow.db == db)
                .expect("registered");
            attempt.deadline = Instant::now();
        }
        assert!(take(db, &retry.digest, "manual").is_err());
        forget(db, None);
    }
}
