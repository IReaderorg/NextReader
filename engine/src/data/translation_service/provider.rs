//! Provider-specific wire formats. Each invocation makes exactly one bounded
//! request. A rate limit or ambiguous network outcome is never retried here.
use crate::{
    data::service_http,
    domain::{reading_preferences::ReadingServer, translation_service::TranslationIssue as Issue},
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::atomic::AtomicBool;
use zeroize::Zeroizing;

const RESPONSE_BYTES: usize = 256 * 1024;
#[cfg(target_os = "android")]
mod device;

pub(super) fn check_key(server: &ReadingServer, value: &str) -> Result<(), Issue> {
    if (server.requires_key() && value.trim().is_empty())
        || ((server.provider == "googleTranslate"
            || server.on_device()
            || (server.provider == "ollama"
                && service_http::lan_ollama(&server.endpoint, "/api/chat").is_some()))
            && !value.is_empty())
    {
        return Err(Issue::Credentials);
    }
    Ok(())
}

pub(super) fn translate(
    server: &ReadingServer,
    texts: &[&str],
    api_key: &str,
    cancelled: &AtomicBool,
) -> Result<Vec<String>, Issue> {
    check_key(server, api_key)?;
    if server.on_device() {
        #[cfg(target_os = "android")]
        return device::translate(server, texts, cancelled);
        #[cfg(not(target_os = "android"))]
        return Err(Issue::Unavailable);
    }
    if server.provider == "googleTranslate" {
        return google(server, texts, cancelled);
    }
    let (body, auth) = encode(server, texts, api_key)?;
    let mut headers = vec![
        ("Content-Type", "application/json"),
        ("Accept", "application/json"),
    ];
    if server.provider != "ollama" {
        headers.push(("User-Agent", concat!("Omnira/", env!("CARGO_PKG_VERSION"))));
    }
    if let Some(value) = &auth {
        match server.provider.as_str() {
            "claude" => {
                headers.push(("anthropic-version", "2023-06-01"));
                headers.push(("x-api-key", value.as_str()));
            }
            "gemini" => headers.push(("x-goog-api-key", value.as_str())),
            _ => headers.push(("Authorization", value.as_str())),
        }
    }
    let body = serde_json::to_vec(&body).map_err(|_| Issue::Rejected)?;
    let (status, bytes) = if server.provider == "ollama" {
        service_http::ollama_bytes(
            "POST",
            &server.endpoint,
            &headers,
            Some(body),
            RESPONSE_BYTES,
            std::time::Duration::from_secs(120),
            cancelled,
        )
    } else {
        service_http::post_provider_json(
            &server.endpoint,
            &headers,
            body,
            RESPONSE_BYTES,
            cancelled,
        )
    }
    .map_err(|error| transport(&error))?;
    match status {
        200 => decode(&server.provider, &bytes, texts.len()),
        401 | 403 => Err(Issue::Credentials),
        413 => Err(Issue::TooLarge),
        429 => Err(Issue::Busy),
        400 | 422 => Err(Issue::Rejected),
        _ => Err(Issue::Unavailable),
    }
}

fn transport(code: &str) -> Issue {
    match code {
        "service.timeout" => Issue::Timeout,
        "service.limit" => Issue::TooLarge,
        "service.invalid" => Issue::Rejected,
        "service.cancelled" => Issue::Cancelled,
        _ => Issue::Unavailable,
    }
}

fn google(
    server: &ReadingServer,
    texts: &[&str],
    cancelled: &AtomicBool,
) -> Result<Vec<String>, Issue> {
    if texts.is_empty() || (texts.len() > 1 && texts.iter().any(|s| s.contains(['\n', '\r']))) {
        return Err(Issue::Rejected);
    }
    let mut endpoint = url::Url::parse(&server.endpoint).map_err(|_| Issue::Rejected)?;
    endpoint
        .query_pairs_mut()
        .append_pair("client", "gtx")
        .append_pair("sl", &server.source)
        .append_pair("tl", &server.target)
        .append_pair("dt", "t")
        .append_pair("q", &texts.join("\n"));
    if endpoint.as_str().len() > 4096 {
        return Err(Issue::TooLarge);
    }
    let (status, data) = service_http::provider_bytes(
        "GET",
        endpoint.as_str(),
        &[("Accept", "application/json")],
        None,
        RESPONSE_BYTES,
        std::time::Duration::from_secs(40),
        cancelled,
    )
    .map_err(|error| transport(&error))?;
    match status {
        200 => {}
        429 => return Err(Issue::Busy),
        400 | 403 => return Err(Issue::Rejected),
        _ => return Err(Issue::Unavailable),
    }
    let result: Value = serde_json::from_slice(&data).map_err(|_| Issue::BadResponse)?;
    let mut translated = String::new();
    for pair in result[0].as_array().ok_or(Issue::BadResponse)? {
        let value = pair[0].as_str().ok_or(Issue::BadResponse)?;
        if value.trim().is_empty() && pair[1].as_str().is_some_and(|s| !s.trim().is_empty()) {
            return Err(Issue::BadResponse);
        }
        translated.push_str(value);
    }
    let values = if texts.len() == 1 {
        vec![translated]
    } else {
        translated.lines().map(str::to_owned).collect()
    };
    if values.len() != texts.len() || values.iter().any(|s| s.trim().is_empty()) {
        return Err(Issue::BadResponse);
    }
    Ok(values)
}

fn encode(
    server: &ReadingServer,
    texts: &[&str],
    key: &str,
) -> Result<(Value, Option<Zeroizing<String>>), Issue> {
    let auth = |prefix| (!key.is_empty()).then(|| Zeroizing::new(format!("{prefix} {key}")));
    match server.provider.as_str() {
        "huggingFace" if texts.len() == 1 => Ok((json!({"inputs": texts[0]}), auth("Bearer"))),
        "libreTranslate" => {
            let mut payload = json!({
                "q":texts,
                "source":server.source,
                "target":server.target,
                "format":"text"
            });
            if !key.is_empty() {
                payload["api_key"] = Value::String(key.to_owned());
            }
            Ok((payload, None))
        }
        "deepL" => {
            let mut payload = json!({
                "text":texts, "target_lang":server.target.to_ascii_uppercase()
            });
            if server.source != "auto" {
                payload["source_lang"] = Value::String(server.source.to_ascii_uppercase());
            }
            Ok((payload, auth("DeepL-Auth-Key")))
        }
        _ if server.uses_model() => {
            let from = if server.source == "auto" {
                "the detected source language"
            } else {
                &server.source
            };
            let mut system = format!(
                "Translate each string in the provided JSON array from {from} into {}. \
                 Return ONLY a valid JSON array of strings with exactly {} items in the same order, \
                 with no commentary or markdown.",
                server.target,
                texts.len()
            );
            if let Some(tuning) = &server.tuning {
                system.push_str(match tuning.style.as_str() {
                    "literary" => " Preserve literary imagery, cadence and figurative language.",
                    "creative" => {
                        " Use idiomatic expressive language without adding events or details."
                    }
                    "dialogue" => {
                        " Preserve each speaker's voice, dialogue punctuation and register."
                    }
                    _ => " Translate accurately and naturally.",
                });
                system.push_str(match tuning.tone.as_str() {
                    "formal" => " Use a formal register.",
                    "casual" => " Use a conversational register.",
                    "humorous" => " Keep the tone light and convey jokes naturally.",
                    _ => "",
                });
                if tuning.preserve_novel_style {
                    system.push_str(" Preserve the novel's narrative voice, perspective, names and paragraph structure.");
                }
            }
            if !server.prompt.is_empty() {
                system.push(' ');
                system.push_str(&server.prompt);
            }
            let user = serde_json::to_string(texts).map_err(|_| Issue::Rejected)?;
            if server.provider == "claude" {
                return Ok((
                    json!({
                        "model":server.model, "system":system,
                        "messages":[{"role":"user","content":user}],
                        "max_tokens":8192, "temperature":0.2
                    }),
                    Some(Zeroizing::new(key.to_owned())),
                ));
            }
            if server.provider == "gemini" {
                return Ok((
                    json!({
                        "systemInstruction":{"parts":[{"text":system}]},
                        "contents":[{"role":"user","parts":[{"text":user}]}],
                        "generationConfig":{"temperature":0.2,"responseMimeType":"application/json"}
                    }),
                    Some(Zeroizing::new(key.to_owned())),
                ));
            }
            let mut body = json!({
                "model":server.model,
                "messages":[
                    {"role":"system","content":system},
                    {"role":"user","content":user}
                ]
            });
            if server.provider == "ollama" {
                body["stream"] = json!(false);
                body["options"] = json!({"temperature":0.2});
                if let Some(tuning) = &server.tuning
                    && tuning.context_tokens > 0
                {
                    body["options"]["num_ctx"] = json!(tuning.context_tokens);
                }
            } else {
                body["temperature"] = json!(0.2);
            }
            Ok((body, auth("Bearer")))
        }
        _ => Err(Issue::Rejected),
    }
}

#[derive(Deserialize)]
struct Libre {
    #[serde(rename = "translatedText")]
    text: LibreText,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum LibreText {
    Single(String),
    Multiple(Vec<String>),
}

#[derive(Deserialize)]
struct DeepL {
    translations: Vec<Translated>,
}

#[derive(Deserialize)]
struct Translated {
    text: String,
}

#[derive(Deserialize)]
struct Chat {
    choices: Vec<Choice>,
}

#[derive(Deserialize)]
struct Choice {
    message: Message,
}

#[derive(Deserialize)]
struct Message {
    content: MessageContent,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum MessageContent {
    Text(String),
    Parts(Vec<MessagePart>),
}

#[derive(Deserialize)]
struct MessagePart {
    #[serde(default)]
    text: Option<String>,
}

impl MessageContent {
    fn into_string(self) -> String {
        match self {
            Self::Text(text) => text,
            Self::Parts(parts) => parts.into_iter().filter_map(|p| p.text).collect(),
        }
    }
}

fn strip_reasoning(raw: &str) -> &str {
    let mut current = raw.trim();
    while let Some(after) = current.strip_prefix("<think>") {
        let Some((_, rest)) = after.split_once("</think>") else {
            break;
        };
        current = rest.trim();
    }
    current
}

#[derive(Deserialize)]
#[serde(untagged)]
enum ChatOutput {
    List(Vec<String>),
    Object {
        #[serde(alias = "items")]
        translations: Vec<String>,
    },
    Single(String),
}

fn parse_chat_output(candidate: &str, count: usize) -> Option<Vec<String>> {
    match serde_json::from_str::<ChatOutput>(candidate.trim()).ok()? {
        ChatOutput::List(values)
        | ChatOutput::Object {
            translations: values,
        } if values.len() == count => Some(values),
        ChatOutput::Single(value) if count == 1 => Some(vec![value]),
        _ => None,
    }
}

fn extract_fenced(raw: &str) -> Option<&str> {
    let start = raw.find("```")?;
    let after = &raw[start + 3..];
    let (_, body) = after.split_once('\n')?;
    let end = body.rfind("```")?;
    Some(body[..end].trim())
}

fn extract_bracketed(raw: &str, open: char, close: char) -> Option<&str> {
    let start = raw.find(open)?;
    let end = raw.rfind(close)?;
    (end > start).then(|| raw[start..=end].trim())
}

fn decode_chat_content(message: &str, count: usize) -> Result<Vec<String>, Issue> {
    let raw = strip_reasoning(message);
    if let Some(values) = parse_chat_output(raw, count) {
        return Ok(values);
    }
    if let Some(fenced) = extract_fenced(raw)
        && let Some(values) = parse_chat_output(fenced, count)
    {
        return Ok(values);
    }
    if let Some(bracketed) = extract_bracketed(raw, '[', ']')
        && let Some(values) = parse_chat_output(bracketed, count)
    {
        return Ok(values);
    }
    if let Some(object) = extract_bracketed(raw, '{', '}')
        && let Some(values) = parse_chat_output(object, count)
    {
        return Ok(values);
    }
    Err(Issue::BadResponse)
}

fn decode(provider: &str, data: &[u8], count: usize) -> Result<Vec<String>, Issue> {
    let invalid = |_| Issue::BadResponse;
    let values = match provider {
        "huggingFace" => {
            let response: Value = serde_json::from_slice(data).map_err(invalid)?;
            let item = if response.is_array() {
                &response[0]
            } else {
                &response
            };
            let translated = item["translation_text"]
                .as_str()
                .or_else(|| item["generated_text"].as_str())
                .ok_or(Issue::BadResponse)?;
            vec![translated.to_owned()]
        }
        "libreTranslate" => match serde_json::from_slice::<Libre>(data).map_err(invalid)?.text {
            LibreText::Single(text) => vec![text],
            LibreText::Multiple(texts) => texts,
        },
        "deepL" => serde_json::from_slice::<DeepL>(data)
            .map_err(invalid)?
            .translations
            .into_iter()
            .map(|item| item.text)
            .collect(),
        "openAiCompatible" | "ollama" | "openAi" | "openRouter" | "deepSeek" | "nvidia"
        | "claude" | "gemini" => {
            let message = match provider {
                "claude" | "gemini" => {
                    let response: Value = serde_json::from_slice(data).map_err(invalid)?;
                    let parts = if provider == "claude" {
                        &response["content"]
                    } else {
                        &response["candidates"][0]["content"]["parts"]
                    };
                    parts
                        .as_array()
                        .ok_or(Issue::BadResponse)?
                        .iter()
                        .filter(|item| item["thought"] != true)
                        .filter_map(|item| item["text"].as_str())
                        .collect::<String>()
                }
                "ollama" => serde_json::from_slice::<Choice>(data)
                    .map_err(invalid)?
                    .message
                    .content
                    .into_string(),
                _ => serde_json::from_slice::<Chat>(data)
                    .map_err(invalid)?
                    .choices
                    .into_iter()
                    .next()
                    .ok_or(Issue::BadResponse)?
                    .message
                    .content
                    .into_string(),
            };
            decode_chat_content(&message, count)?
        }
        _ => return Err(Issue::Rejected),
    };
    if values.len() != count {
        return Err(Issue::BadResponse);
    }
    Ok(values)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_wrong_shape_count_and_non_string_items_without_returning_remote_details() {
        for (provider, response) in [
            ("libreTranslate", json!({"translatedText":"only one"})),
            ("libreTranslate", json!({"translatedText":["one", 4]})),
            (
                "deepL",
                json!({"translations":[{"text":"one"}, {"message":"private"}]}),
            ),
            (
                "openAiCompatible",
                json!({"choices":[{"message":{"content":"[\"only one\"]"}}]}),
            ),
            (
                "openAiCompatible",
                json!({"choices":[{"message":{"content":"explanation"}}]}),
            ),
        ] {
            assert_eq!(
                decode(provider, response.to_string().as_bytes(), 2),
                Err(Issue::BadResponse)
            );
        }
        assert_eq!(
            decode("libreTranslate", b"\xff", 1),
            Err(Issue::BadResponse)
        );
        assert_eq!(transport("service.timeout"), Issue::Timeout);
        assert_eq!(transport("service.limit"), Issue::TooLarge);
        assert_eq!(transport("private provider detail"), Issue::Unavailable);
    }

    #[test]
    fn optional_credentials_and_language_variants_are_provider_specific() {
        let mut settings = ReadingServer {
            endpoint: String::new(),
            source: "de".into(),
            target: "pt-br".into(),
            provider: "deepL".into(),
            model: String::new(),
            prompt: String::new(),
            tuning: None,
        };
        let (body, auth) = encode(&settings, &["Hello"], "").expect("deepL request");
        assert_eq!(body["source_lang"], "DE");
        assert_eq!(body["target_lang"], "PT-BR");
        assert!(auth.is_none());
        settings.provider = "libreTranslate".into();
        let (body, auth) = encode(&settings, &["Hello"], "").expect("libre request");
        assert!(body.get("api_key").is_none());
        assert!(auth.is_none());
        for wrapped in [
            json!({"items":["A"]}),
            json!({"translations":["A"]}),
            json!(["A"]),
        ] {
            let payload = json!({"choices":[{"message":{"content":wrapped.to_string()}}]});
            assert_eq!(
                decode("openAiCompatible", payload.to_string().as_bytes(), 1)
                    .expect("chat response"),
                vec!["A"]
            );
        }
        let thinking = json!({
            "choices": [{
                "message": {
                    "content": "<think>plan</think>\n```json\n[\"Translated\"]\n```"
                }
            }]
        });
        assert_eq!(
            decode("openAiCompatible", thinking.to_string().as_bytes(), 1)
                .expect("thinking chat response"),
            vec!["Translated"]
        );
        let parts = json!({
            "choices": [{
                "message": {
                    "content": [{"type": "text", "text": "[\"Part\"]"}]
                }
            }]
        });
        assert_eq!(
            decode("openAiCompatible", parts.to_string().as_bytes(), 1)
                .expect("structured parts response"),
            vec!["Part"]
        );
        for (content, expected) in [
            (
                "Here is the translation:\n```json\n[\"Bonjour\", \"Lune\"]\n```\nDone.",
                vec!["Bonjour", "Lune"],
            ),
            ("Sure! [\"Bonjour\", \"Lune\"]", vec!["Bonjour", "Lune"]),
        ] {
            let wrapped = json!({"choices": [{"message": {"content": content}}]});
            assert_eq!(
                decode("openAiCompatible", wrapped.to_string().as_bytes(), 2)
                    .expect("extracted chat array"),
                expected
            );
        }
        let single_string = json!({"choices": [{"message": {"content": "\"Seul\""}}]});
        assert_eq!(
            decode("openAiCompatible", single_string.to_string().as_bytes(), 1)
                .expect("single JSON string"),
            vec!["Seul"]
        );
    }
}
