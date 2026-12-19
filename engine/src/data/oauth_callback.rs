//! Single loopback receiver for OAuth providers. The verifier and any
//! callback result disappear on cancellation, expiry or process exit.
use base64::{Engine as _, engine::general_purpose::URL_SAFE_NO_PAD};
use sha2::{Digest, Sha256};
use std::{
    io::{Read, Write},
    net::{Ipv4Addr, TcpListener, TcpStream},
    sync::Mutex,
    thread,
    time::{Duration, Instant},
};
use zeroize::Zeroizing;

const MAX_ATTEMPTS: usize = 8;
const MAX_QUERY: usize = 8192;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Scope {
    Drive,
    Tracking,
}
pub(super) enum Pkce {
    S256,
    Plain,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Error {
    Unavailable,
    Invalid,
    Busy,
    Storage,
    Callback,
    Expired,
    Pending,
}

pub(super) struct Listener {
    pub scope: Scope,
    pub port: u16,
    pub path: &'static str,
    pub lifetime: Duration,
    pub pkce: Pkce,
}

pub(super) struct Start {
    pub state: String,
    pub challenge: Zeroizing<String>,
    pub redirect: String,
    pub digest: String,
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
    scope: Scope,
    path: &'static str,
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

fn nonce<const N: usize>() -> Result<String, Error> {
    let mut raw = Zeroizing::new([0u8; N]);
    getrandom::fill(raw.as_mut()).map_err(|_| Error::Storage)?;
    Ok(URL_SAFE_NO_PAD.encode(raw.as_ref()))
}

fn digest(state: &str) -> String {
    nextreader_source_host::runtime::sha256_hex(state.as_bytes())
}

fn visible_ascii(value: &str, max: usize) -> bool {
    !value.is_empty() && value.len() <= max && value.bytes().all(|b| b.is_ascii_graphic())
}

pub(super) fn start(db: &str, listener: Listener, reply: &str) -> Result<Start, Error> {
    if reply.trim().is_empty() || reply.len() > 2048 || reply.contains('\0') {
        return Err(Error::Invalid);
    }
    let socket =
        TcpListener::bind((Ipv4Addr::LOCALHOST, listener.port)).map_err(|_| Error::Unavailable)?;
    socket.set_nonblocking(true).map_err(|_| Error::Storage)?;
    let redirect = format!(
        "http://{}{}",
        socket.local_addr().map_err(|_| Error::Storage)?,
        listener.path
    );
    let state = match listener.pkce {
        Pkce::S256 => nonce::<32>()?,
        Pkce::Plain => nonce::<48>()?,
    };
    let key = digest(&state);
    let verifier = Zeroizing::new(match listener.pkce {
        Pkce::S256 => nonce::<32>()?,
        Pkce::Plain => nonce::<48>()?,
    });
    let challenge = match listener.pkce {
        Pkce::S256 => Zeroizing::new(URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))),
        Pkce::Plain => verifier.clone(),
    };
    let mut pending = PENDING.lock().map_err(|_| Error::Storage)?;
    if pending.active.len() >= MAX_ATTEMPTS {
        return Err(Error::Busy);
    }
    if !pending.running {
        thread::Builder::new()
            .name("oauth-callback".into())
            .spawn(listen)
            .map_err(|_| Error::Storage)?;
        pending.running = true;
    }
    pending.active.push(Attempt {
        scope: listener.scope,
        path: listener.path,
        db: db.to_owned(),
        digest: key.clone(),
        redirect: redirect.clone(),
        verifier,
        message: reply.to_owned(),
        deadline: Instant::now() + listener.lifetime,
        listener: Some(socket),
        result: None,
        requests: 0,
    });
    Ok(Start {
        state,
        challenge,
        redirect,
        digest: key,
    })
}

pub(super) fn forget(db: &str, scope: Scope, except: Option<&str>) {
    if let Ok(mut pending) = PENDING.lock() {
        pending
            .active
            .retain(|flow| flow.scope != scope || flow.db != db || except == Some(&flow.digest));
    }
}

pub(super) fn cancel(db: &str, scope: Scope, key: &str) {
    if let Ok(mut pending) = PENDING.lock() {
        pending
            .active
            .retain(|flow| flow.scope != scope || flow.db != db || flow.digest != key);
    }
}

fn parse_query(query: &str, expected: &str) -> Result<Reply, Error> {
    if query.len() > MAX_QUERY || query.contains('#') || !query.is_ascii() {
        return Err(Error::Callback);
    }
    let (mut state, mut code, mut denied) = (None, None, false);
    for (key, value) in url::form_urlencoded::parse(query.as_bytes()) {
        match key.as_ref() {
            "state" if state.is_none() => state = Some(value),
            "code" if code.is_none() => code = Some(value),
            "error" if !denied && !value.is_empty() => denied = true,
            "code" | "state" | "error" => return Err(Error::Callback),
            _ => {}
        }
    }
    if !state.is_some_and(|value| digest(&value) == expected) {
        return Err(Error::Callback);
    }
    match (code, denied) {
        (Some(value), false) if visible_ascii(&value, 4096) => {
            Ok(Reply::Code(Zeroizing::new(value.into_owned())))
        }
        (None, true) => Ok(Reply::Denied),
        _ => Err(Error::Callback),
    }
}

pub(super) fn take(
    db: &str,
    scope: Scope,
    key: &str,
    callback: &str,
) -> Result<Option<Proof>, Error> {
    if scope != Scope::Drive && !callback.is_empty() {
        return Err(Error::Callback);
    }
    let mut pending = PENDING.lock().map_err(|_| Error::Storage)?;
    let index = pending
        .active
        .iter()
        .position(|a| {
            a.scope == scope && a.db == db && a.digest == key && a.deadline > Instant::now()
        })
        .ok_or(Error::Expired)?;
    let flow = &mut pending.active[index];
    let result = if matches!(flow.result, Some(Reply::Denied)) {
        // A provider denial is final for this attempt, even if another
        // client has an old copy of an authorization code.
        Reply::Denied
    } else if callback.is_empty() {
        flow.result.take().ok_or(Error::Pending)?
    } else if let Some(query) = callback
        .strip_prefix(&flow.redirect)
        .and_then(|rest| rest.strip_prefix('?'))
    {
        parse_query(query, key)?
    } else if visible_ascii(callback, 4096) && !callback.contains([':', '?', '#', '&', '%', '\\']) {
        // Manual entry still requires the current, unexpired PKCE verifier.
        Reply::Code(Zeroizing::new(callback.to_owned()))
    } else {
        return Err(Error::Callback);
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
                Some((socket, attempt.digest.clone(), attempt.path))
            })
        };
        if let Some((mut stream, key, path)) = incoming {
            let message = receive(&mut stream, &key, path);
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

fn receive(stream: &mut TcpStream, key: &str, path: &str) -> Option<String> {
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
        .strip_prefix("GET ")?
        .strip_prefix(path)?
        .strip_prefix('?')?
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
pub(super) fn expire(db: &str, scope: Scope, key: &str) {
    let mut pending = PENDING.lock().expect("pending");
    let attempt = pending
        .active
        .iter_mut()
        .find(|flow| flow.db == db && flow.scope == scope && flow.digest == key)
        .expect("registered");
    attempt.deadline = Instant::now();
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

    #[test]
    fn reservations_do_not_cross_provider_or_library_boundaries() {
        let db = "isolated";
        let listener = Listener {
            scope: Scope::Tracking,
            port: 0,
            path: "/oauth",
            lifetime: Duration::from_secs(5),
            pkce: Pkce::Plain,
        };
        let handoff = start(db, listener, "Return").expect("reserve");
        let key = &handoff.digest;
        forget(db, Scope::Drive, None);
        assert!(matches!(
            take(db, Scope::Drive, key, "code"),
            Err(Error::Expired)
        ));
        assert!(matches!(
            take(db, Scope::Tracking, key, "code"),
            Err(Error::Callback)
        ));
        assert!(matches!(
            take(db, Scope::Tracking, key, ""),
            Err(Error::Pending)
        ));
        expire(db, Scope::Tracking, key);
        assert!(matches!(
            take(db, Scope::Tracking, key, ""),
            Err(Error::Expired)
        ));
        forget(db, Scope::Tracking, None);
    }
}
