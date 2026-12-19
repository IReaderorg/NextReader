//! Small, deterministic wire samples matching the existing engine fixtures.
//! Input text and credentials are never reflected in a response.
use super::http::Request;
use serde_json::{Value, json};

pub(in crate::dev) const PUBLIC: &str = "synthetic-public-key";
const SESSION: &str = "synthetic-user-session";
const REFRESH: &str = "synthetic-refresh";
const PASSWORD: &str = "fixture-only";
const EMAIL: &str = "reader@example.test";
const BEARER: &str = "Bearer synthetic-user-session";

pub(in crate::dev) fn login() -> nextreader_engine::domain::community::CommunityLogin {
    nextreader_engine::domain::community::CommunityLogin {
        email: EMAIL.into(),
        password: PASSWORD.into(),
        username: String::new(),
    }
}

pub(super) enum Reply {
    Json(Value),
    Html(&'static str),
    Wav(Vec<u8>),
    Empty,
}

impl Reply {
    pub fn add_field(&mut self) {
        if let Self::Json(value) = self {
            let target = match value {
                Value::Array(items) => items.first_mut(),
                value => Some(value),
            };
            if let Some(Value::Object(map)) = target {
                map.insert("futureField".into(), json!({"version":2}));
            }
        }
    }
}

impl Request {
    fn json(&self) -> Result<Value, u16> {
        serde_json::from_slice(&self.bytes).map_err(|_| 400)
    }

    pub fn refresh_grant(&self) -> bool {
        self.path == "/token"
            || self.path == "/auth/v1/token" && self.query == "grant_type=refresh_token"
    }
}

pub(super) fn reply(request: &Request) -> Result<Reply, u16> {
    let auth = request.auth.as_deref();
    if request.api_key.as_deref().is_some_and(|key| key != PUBLIC)
        || !matches!(
            auth,
            None | Some(
                BEARER | "Bearer synthetic-public-key" | "DeepL-Auth-Key synthetic-public-key"
            )
        )
    {
        return Err(401);
    }
    let signed = auth == Some(BEARER);
    let public = request.api_key.as_deref() == Some(PUBLIC);
    let path = request.path.as_str();
    if (path.starts_with("/rest/v1/") || path.starts_with("/auth/v1/")) && !public {
        return Err(401);
    }
    match (request.method.as_str(), path) {
        ("GET", "/popular" | "/latest" | "/search") => Ok(Reply::Html(
            r#"<article class="book"><h2>Starlight Harbor</h2><a class="link" href="/book/starlight">Open</a><span class="author">M. Vale</span></article>"#,
        )),
        ("GET", "/book/starlight") => Ok(Reply::Html(
            r#"<h1 class="title">Starlight Harbor</h1><span class="author">M. Vale</span><div class="summary">A coastal voyage.</div>"#,
        )),
        ("GET", "/book/starlight/chapters") => Ok(Reply::Html(
            r#"<ul class="chapters"><li><a href="/chapter/1">One</a></li></ul>"#,
        )),
        ("GET", "/chapter/1") => Ok(Reply::Html(
            r#"<div id="chapter-body"><p>A small boat crossed the harbor before dawn.</p></div>"#,
        )),
        ("POST", "/translate" | "/v1/chat/completions" | "/v2/translate") => translate(request),
        ("POST", "/" | "/api/tts" | "/v1/audio/speech") if !request.bytes.is_empty() => {
            Ok(Reply::Wav(silence()))
        }
        ("POST", "/auth/v1/token" | "/token") => grant(request),
        ("GET", "/rest/v1/community_announcements" | "/rest/v1/book_reviews") => {
            Ok(Reply::Json(json!([])))
        }
        _ if !signed
            && ["/drive/", "/rest/", "/v2/", "/auth/"]
                .iter()
                .any(|prefix| path.starts_with(prefix)) =>
        {
            Err(401)
        }
        ("POST", "/auth/v1/logout") => Ok(Reply::Empty),
        ("GET", "/rest/v1/users" | "/rest/v1/profiles") => Ok(Reply::Json(
            json!([{"id":"reader-7","username":"Reader","display_name":"Núria","spirit_stones":14,"level":3}]),
        )),
        ("POST", "/rest/v1/rpc/get_user_badges") => Ok(Reply::Json(json!([]))),
        ("POST", "/rest/v1/rpc/is_user_admin") => Ok(Reply::Json(json!(false))),
        (
            "GET",
            "/rest/v1/reading_progress" | "/rest/v1/synced_books" | "/rest/v1/sync_manifest",
        ) => Ok(Reply::Json(json!([]))),
        (
            "POST",
            "/rest/v1/reading_progress" | "/rest/v1/synced_books" | "/rest/v1/sync_manifest",
        ) => Ok(Reply::Empty),
        ("GET", "/drive/v3/files") => Ok(Reply::Json(
            json!({"files":[{"id":"first","name":"First.nrb"}]}),
        )),
        ("GET", "/drive/v3/files/first") => Ok(Reply::Json(
            json!({"id":"first","name":"First.nrb","spaces":["appDataFolder"],"trashed":false}),
        )),
        ("GET", "/v2/users/@me") => Ok(Reply::Json(json!({"id":2,"name":"Reader"}))),
        ("GET", "/v2/manga") => Ok(Reply::Json(
            json!({"data":[{"node":{"id":7,"title":"Starlight Harbor","num_chapters":12}}]}),
        )),
        ("GET", "/v2/manga/7") => Ok(Reply::Json(
            json!({"id":7,"my_list_status":{"status":"reading","score":8,"num_chapters_read":1,"is_rereading":false}}),
        )),
        _ => Err(404),
    }
}

fn grant(request: &Request) -> Result<Reply, u16> {
    if request.path == "/token" {
        let form = std::str::from_utf8(&request.bytes).map_err(|_| 400u16)?;
        let mut grant = false;
        let mut refresh = false;
        for field in form.split('&') {
            match field {
                "grant_type=refresh_token" if !grant => grant = true,
                "refresh_token=synthetic-refresh" if !refresh => refresh = true,
                "client_id=synthetic-client" | "client_secret=synthetic-secret" => {}
                _ => return Err(401),
            }
        }
        if !(grant && refresh) {
            return Err(401);
        }
    } else {
        let body = request.json()?;
        match request.query.as_str() {
            "grant_type=refresh_token" if body["refresh_token"] == REFRESH => {}
            "grant_type=password" if body["email"] == EMAIL && body["password"] == PASSWORD => {}
            _ => return Err(401),
        }
    }
    Ok(Reply::Json(json!({
        "access_token":SESSION,"refresh_token":REFRESH,"token_type":"Bearer",
        "expires_in":3600,"user":{"id":"reader-7","email":EMAIL}
    })))
}

fn translate(request: &Request) -> Result<Reply, u16> {
    let body = request.json()?;
    if body.get("api_key").is_some_and(|key| key != PUBLIC) {
        return Err(401);
    }
    let nested: Value;
    let inputs = match request.path.as_str() {
        "/translate" => &body["q"],
        "/v2/translate" => &body["text"],
        _ => {
            let content = body["messages"][1]["content"].as_str().ok_or(400u16)?;
            nested = serde_json::from_str(content).map_err(|_| 400u16)?;
            &nested
        }
    };
    let count = match inputs {
        Value::Array(items)
            if (1..=64).contains(&items.len()) && items.iter().all(Value::is_string) =>
        {
            items.len()
        }
        Value::String(_) if request.path == "/translate" => 1,
        _ => return Err(400),
    };
    let translated = vec!["Harbor"; count];
    let payload = match request.path.as_str() {
        "/translate" if inputs.is_string() => json!({"translatedText":translated[0]}),
        "/translate" => json!({"translatedText":translated}),
        "/v2/translate" => json!({"translations":vec![json!({"text":"Harbor"});count]}),
        _ => json!({"choices":[{"message":{"content":json!(translated).to_string()}}]}),
    };
    Ok(Reply::Json(payload))
}

/// 100 ms of signed 16-bit mono PCM, 16 kHz.
fn silence() -> Vec<u8> {
    let mut wav = Vec::with_capacity(3244);
    wav.extend(b"RIFF");
    wav.extend(3236u32.to_le_bytes());
    wav.extend(b"WAVEfmt ");
    wav.extend(16u32.to_le_bytes());
    wav.extend(1u16.to_le_bytes());
    wav.extend(1u16.to_le_bytes());
    wav.extend(16000u32.to_le_bytes());
    wav.extend(32000u32.to_le_bytes());
    wav.extend(2u16.to_le_bytes());
    wav.extend(16u16.to_le_bytes());
    wav.extend(b"data");
    wav.extend(3200u32.to_le_bytes());
    wav.resize(3244, 0);
    wav
}
