//! Validate the complete document. No sanitised fragment of a rejected
//! response is delivered. Cookie-only receipts do not call this module.
use crate::cookies::StoredCookie;
use crate::protocol::HostHttpResponse;
use regex::Regex;
use scraper::{ElementRef, Html, Node};
use std::sync::LazyLock;
use url::Url;

const AUTH: &str = "source.authentication";
const VERIFY: &str = "source.verification";
const DENIED: &str = "source.permission";
const LIMIT: &str = "source.limit";
const MAX_NODES: usize = 65_536;

pub(super) fn media_type(raw: &str) -> Result<String, String> {
    if raw.len() > 256 || raw.contains(char::is_control) {
        return Err(DENIED.into());
    }
    let mime = raw
        .split(';')
        .next()
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    match mime.as_str() {
        "text/html"
        | "application/xhtml+xml"
        | "text/plain"
        | "text/xml"
        | "application/xml"
        | "application/atom+xml"
        | "application/rss+xml"
        | "application/json"
        | "text/json"
        | "application/ld+json" => Ok(mime),
        _ => Err(DENIED.into()),
    }
}

fn key(raw: &str) -> String {
    if raw.len() > 128 {
        return String::new();
    }
    raw.bytes()
        .filter(u8::is_ascii_alphanumeric)
        .map(|b| b.to_ascii_lowercase() as char)
        .collect()
}

fn secret(raw: &str) -> bool {
    matches!(
        key(raw).as_str(),
        "password"
            | "passwd"
            | "passphrase"
            | "passcode"
            | "pwd"
            | "userpassword"
            | "currentpassword"
            | "newpassword"
            | "passwordconfirmation"
            | "onetimecode"
            | "otp"
            | "totp"
            | "mfacode"
            | "verificationcode"
            | "accesstoken"
            | "refreshtoken"
            | "idtoken"
            | "authtoken"
            | "bearertoken"
            | "sessiontoken"
            | "sessionid"
            | "jwt"
            | "authorization"
            | "clientsecret"
            | "apikey"
            | "xapikey"
            | "privatekey"
            | "csrftoken"
            | "csrfmiddlewaretoken"
            | "xcsrftoken"
            | "xsrftoken"
            | "xxsrftoken"
            | "authenticitytoken"
            | "requestverificationtoken"
            | "csrf"
            | "xsrf"
            | "cookie"
            | "cookies"
            | "setcookie"
            | "devicecode"
            | "codeverifier"
            | "samlresponse"
            | "token"
    )
}

fn login_route(raw: &str) -> bool {
    let base = raw
        .split(['?', '#'])
        .next()
        .unwrap_or_default()
        .trim_end_matches('/');
    let last = base.rsplit('/').next().unwrap_or_default();
    matches!(
        key(last).as_str(),
        "login"
            | "loginphp"
            | "wploginphp"
            | "signin"
            | "signon"
            | "authenticate"
            | "signinstep"
            | "changepassword"
            | "resetpassword"
            | "forgotpassword"
            | "verifyotp"
            | "twofactor"
            | "mfa"
            | "authorize"
            | "signup"
            | "register"
    )
}

fn heading(text: &str) -> Result<(), String> {
    if text.len() > 512 {
        return Ok(());
    }
    let title = text
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_ascii_lowercase();
    let title = title.replace(" - ", " | ").replace(" — ", " | ");
    for part in title.split(" | ") {
        let part = part.trim_matches([' ', '.', '!', '…']);
        if [
            "please log in to ",
            "please sign in to ",
            "sign in to read ",
            "log in to read ",
        ]
        .iter()
        .any(|prefix| part.starts_with(*prefix))
        {
            return Err(AUTH.into());
        }
        if part.starts_with("checking your browser before ")
            || part.starts_with("verify you are human to ")
        {
            return Err(VERIFY.into());
        }
        match part {
            "log in"
            | "login"
            | "sign in"
            | "authentication required"
            | "please sign in"
            | "please log in"
            | "session expired"
            | "login required"
            | "sign in to continue"
            | "log in to continue"
            | "login_required"
            | "invalid_token"
            | "unauthorized"
            | "401 unauthorized"
            | "401"
            | "two-factor authentication"
            | "enter your password" => return Err(AUTH.into()),
            "just a moment"
            | "verify you are human"
            | "verify you're human"
            | "checking your browser"
            | "security verification"
            | "human verification"
            | "captcha"
            | "captcha_required"
            | "verification_required"
            | "verification required"
            | "are you a robot?" => return Err(VERIFY.into()),
            "403" | "403 forbidden" | "access denied" | "forbidden" | "permission denied"
            | "access restricted" | "unauthorised" | "access_denied" | "permission_denied" => {
                return Err(DENIED.into());
            }
            "payment required" | "subscription required" | "subscribe to continue" => {
                return Err("source.subscription".into());
            }
            _ => {}
        }
    }
    Ok(())
}

fn literal(data: &str) -> bool {
    // Match assignments, headers and structured fields, never a bare word
    // such as "login" in a navigation link or "password" in an article.
    static PRIVATE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r#"(?ix)
        (?:^|[\r\n])[\x20\t]*(?:set-cookie|cookie)\s*:\s*[^\s=;]+=
        | \b(?:authorization|proxy-authorization)\s*:\s*(?:bearer|basic)\s+\S
        | \bbearer[\x20\t]+[a-z0-9._~+/=-]{8,}
        | \bdocument\s*\.\s*cookie\s*=\s*["'][^"']+=
        | (?:^|[^a-z0-9])(?:access[_-]?token|refresh[_-]?token|id[_-]?token|
            (?:auth|bearer|session)[_-]?token|session[_-]?id|client[_-]?secret|
            api[_-]?key|csrf(?:middleware)?[_-]?token|xsrf[_-]?token|password|
            passwd|authorization|device[_-]?code|code[_-]?verifier|authenticity[_-]?token)
            ["']?\s*[:=]\s*(?:["'][^"'\s]|[a-z0-9_+/.-]{3,})
        | ["'](?:cookie|cookies|set-cookie|token|jwt|csrf|xsrf|otp)["']\s*:\s*["'][^"'\s]
        | [\?&](?:token|session|cookie|jwt|signature|x-amz-signature)=[^&"'\s]
        | -----BEGIN\x20(?:RSA\x20|EC\x20|OPENSSH\x20)?PRIVATE\x20KEY-----
        | \beyJ[a-z0-9_-]{8,}\.[a-z0-9_-]{8,}\.[a-z0-9_-]{8,}
    "#,
        )
        .expect("fixed credential syntax")
    });
    PRIVATE.is_match(data)
}

fn echoed(text: &str, cookies: &[StoredCookie]) -> bool {
    cookies.iter().any(|cookie| {
        let value = cookie.value.as_str();
        text.contains(&format!("{}={value}", cookie.name))
            || (value.len() >= 4 && text.contains(value))
            || text.trim() == value
            || (value.len() >= 3 && text.contains(&format!("\"{value}\"")))
    })
}

fn restricted(text: &str, cookies: &[StoredCookie]) -> Result<(), String> {
    if literal(text) || echoed(text, cookies) {
        return Err(AUTH.into());
    }
    if text.contains('%') {
        let decoded = percent_encoding::percent_decode_str(text).decode_utf8_lossy();
        if literal(&decoded) || echoed(&decoded, cookies) {
            return Err(AUTH.into());
        }
    }
    Ok(())
}

fn inspect_element(node: &ElementRef<'_>) -> Result<(), String> {
    let tag = node.value().name();
    let attr = |name: &str| node.value().attr(name).unwrap_or("").trim();
    let form = matches!(tag, "form" | "input" | "textarea" | "select" | "button");
    if form
        && (login_route(attr("action"))
            || login_route(attr("formaction"))
            || matches!(
                key(attr("id")).as_str(),
                "loginform" | "signinform" | "passwordform"
            )
            || matches!(key(attr("name")).as_str(), "loginform" | "signinform")
            || (tag == "form" && (login_route(attr("id")) || login_route(attr("name")))))
    {
        return Err(AUTH.into());
    }
    if matches!(tag, "input" | "textarea" | "select") {
        let kind = attr("type");
        if kind.eq_ignore_ascii_case("password")
            || secret(attr("name"))
            || secret(attr("id"))
            || attr("autocomplete").split_ascii_whitespace().any(|value| {
                matches!(
                    key(value).as_str(),
                    "username"
                        | "currentpassword"
                        | "newpassword"
                        | "onetimecode"
                        | "webauthn"
                        | "ccnumber"
                        | "cccsc"
                )
            })
            || matches!(
                key(attr("name")).as_str(),
                "username" | "userlogin" | "userpass"
            )
            || (kind.eq_ignore_ascii_case("email") && !attr("value").is_empty())
        {
            return Err(AUTH.into());
        }
    }
    if tag == "script" && node.text().any(|text| text.contains("_cf_chl_opt")) {
        return Err(VERIFY.into());
    }
    if tag == "meta" {
        let directive = attr("http-equiv");
        if directive.eq_ignore_ascii_case("refresh") {
            return Err(DENIED.into());
        }
        if !attr("content").is_empty()
            && (secret(attr("name")) || secret(attr("property")) || secret(directive))
        {
            return Err(AUTH.into());
        }
    }
    if tag == "iframe" && (login_route(attr("src")) || !attr("srcdoc").is_empty()) {
        return Err(DENIED.into());
    }
    if matches!(tag, "iframe" | "script" | "form") {
        let address = if tag == "form" {
            attr("action")
        } else {
            attr("src")
        }
        .to_ascii_lowercase();
        if address.contains("/cdn-cgi/challenge-platform/")
            || address.contains("challenges.cloudflare.com/")
            || address.contains("/recaptcha/api2/")
            || address.contains("hcaptcha.com/captcha/")
        {
            return Err(VERIFY.into());
        }
    }
    if [attr("id"), attr("name"), attr("class")]
        .into_iter()
        .flat_map(str::split_ascii_whitespace)
        .any(|token| {
            matches!(
                key(token).as_str(),
                "challengeform"
                    | "cfchallenge"
                    | "cfwrapperchallenge"
                    | "cfturnstile"
                    | "cfturnstileresponse"
                    | "grecaptcha"
                    | "grecaptcharesponse"
                    | "hcaptcha"
                    | "hcaptcharesponse"
                    | "captchachallenge"
                    | "captchaform"
                    | "captcha"
                    | "challengerunning"
                    | "cfchallengerunning"
                    | "cfchallengeform"
            )
        })
    {
        return Err(VERIFY.into());
    }
    for (name, value) in node.value().attrs() {
        if !value.is_empty() && secret(name.strip_prefix("data-").unwrap_or(name)) {
            return Err(AUTH.into());
        }
    }
    if matches!(tag, "title" | "h1") {
        let mut text = String::new();
        for part in node.text().take(64) {
            if text.len() + part.len() > 512 {
                return Ok(());
            }
            text.push_str(part);
        }
        heading(&text)?;
    }
    Ok(())
}

fn structured(body: &str, cookies: &[StoredCookie], needed: bool) -> Result<(), String> {
    let Ok(root) = serde_json::from_str::<serde_json::Value>(body) else {
        if needed {
            return Err("source.invalid_response".into());
        }
        return Ok(());
    };
    let mut pending = vec![&root];
    let mut remaining = MAX_NODES;
    let mut decoded = String::new();
    while let Some(item) = pending.pop() {
        remaining = remaining.checked_sub(1).ok_or(LIMIT)?;
        match item {
            serde_json::Value::Array(rows) => {
                if rows.len() + pending.len() > remaining {
                    return Err(LIMIT.into());
                }
                pending.extend(rows);
            }
            serde_json::Value::Object(map) => {
                if map.len() + pending.len() > remaining {
                    return Err(LIMIT.into());
                }
                for (field, value) in map {
                    if secret(field)
                        && !value.is_null()
                        && value.as_bool() != Some(false)
                        && value.as_str() != Some("")
                    {
                        return Err(AUTH.into());
                    }
                    let name = key(field);
                    if matches!(name.as_str(), "loginrequired" | "authenticationrequired")
                        && value.as_bool() == Some(true)
                    {
                        return Err(AUTH.into());
                    }
                    if matches!(name.as_str(), "verificationrequired" | "captcharequired")
                        && value.as_bool() == Some(true)
                    {
                        return Err(VERIFY.into());
                    }
                    if matches!(
                        name.as_str(),
                        "error" | "status" | "statuscode" | "httpstatus"
                    ) {
                        if let Some(label) = value.as_str() {
                            heading(label)?;
                        }
                        match value.as_u64() {
                            Some(401 | 407 | 419) => return Err(AUTH.into()),
                            Some(403 | 451) => return Err(DENIED.into()),
                            Some(402) => return Err("source.subscription".into()),
                            _ => {}
                        }
                    }
                    pending.push(value);
                }
            }
            serde_json::Value::String(text) => {
                decoded.push_str(text);
                decoded.push('\n');
            }
            _ => {}
        }
    }
    restricted(&decoded, cookies)
}

pub(super) fn validate(
    response: &HostHttpResponse,
    mime: &str,
    cookies: &[StoredCookie],
) -> Result<(), String> {
    let body = response.body.trim_start_matches('\u{feff}').trim();
    if body.contains('\0') || body.is_empty() {
        return Err("source.invalid_response".into());
    }
    let url = Url::parse(&response.final_url).map_err(|_| DENIED)?;
    let path = url.path().trim_matches('/');
    if login_route(path)
        && (!path.contains('/')
            || path.split('/').next().is_some_and(|v| {
                matches!(
                    key(v).as_str(),
                    "account" | "accounts" | "auth" | "user" | "users" | "oauth" | "oauth2"
                )
            }))
    {
        return Err(AUTH.into());
    }
    if url
        .query_pairs()
        .any(|(name, value)| secret(&name) && !value.is_empty())
    {
        return Err(AUTH.into());
    }
    if response.headers.keys().any(|name| {
        name.eq_ignore_ascii_case("www-authenticate")
            || name.eq_ignore_ascii_case("proxy-authenticate")
    }) {
        return Err(AUTH.into());
    }
    restricted(body, cookies)?;
    let json = matches!(
        mime,
        "application/json" | "application/ld+json" | "text/json"
    );
    if json || body.starts_with(['{', '[']) {
        structured(body, cookies, json)?;
    }
    if !body.contains('<') {
        return heading(body);
    }
    if body
        .bytes()
        .filter(|&b| b == b'<')
        .take(MAX_NODES + 1)
        .count()
        > MAX_NODES
    {
        return Err(LIMIT.into());
    }
    // Use the same HTML5 parser as the guest host. Inspect decoded attributes
    // and text without serialising a second copy of each subtree.
    let document = Html::parse_document(body);
    let mut decoded = String::new();
    let mut remaining = MAX_NODES;
    let mut headings = 128usize;
    let mut short_text = Some(String::new());
    for node in document.root_element().descendants() {
        remaining = remaining.checked_sub(1).ok_or(LIMIT)?;
        if let Some(element) = ElementRef::wrap(node) {
            if matches!(element.value().name(), "title" | "h1") {
                headings = headings.checked_sub(1).ok_or(LIMIT)?;
            }
            inspect_element(&element)?;
            let name = element.value().name().rsplit(':').next().unwrap_or("");
            if secret(name) && element.first_child().is_some() {
                return Err(AUTH.into());
            }
            for (_, value) in element.value().attrs() {
                decoded.push_str(value);
                decoded.push('\n');
            }
        } else if let Node::Text(text) = node.value() {
            let content = text.trim();
            if !content.is_empty()
                && let Some(summary) = short_text.as_mut()
                && !node
                    .ancestors()
                    .take(16)
                    .filter_map(ElementRef::wrap)
                    .any(|parent| {
                        matches!(
                            parent.value().name(),
                            "script"
                                | "style"
                                | "a"
                                | "title"
                                | "button"
                                | "option"
                                | "nav"
                                | "footer"
                        )
                    })
            {
                if summary.len() + content.len() > 512 {
                    short_text = None;
                } else {
                    summary.push_str(content);
                    summary.push(' ');
                }
            }
            if content.starts_with(['{', '[']) && content.contains('\\') {
                structured(content, cookies, false)?;
            }
            decoded.push_str(text);
            decoded.push('\n');
        }
        if decoded.len() > crate::cache::MAX_CACHED_ENTRY_BYTES {
            return Err(LIMIT.into());
        }
    }
    if let Some(text) = short_text {
        heading(&text)?;
    }
    restricted(&decoded, cookies)
}

#[cfg(test)]
mod tests;
