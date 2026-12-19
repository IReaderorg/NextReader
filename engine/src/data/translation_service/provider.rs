//! Provider-specific wire formats. Each invocation makes exactly one bounded
//! POST. A rate limit or ambiguous network outcome is never retried here.
use crate::{
    data::service_http,
    domain::{reading_preferences::ReadingServer, translation_service::TranslationIssue as Issue},
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::atomic::AtomicBool;
use zeroize::Zeroizing;

const RESPONSE_BYTES: usize = 256 * 1024;

pub(super) fn translate(
    server: &ReadingServer,
    texts: &[&str],
    api_key: &str,
    cancelled: &AtomicBool,
) -> Result<Vec<String>, Issue> {
    let (body, auth) = encode(server, texts, api_key)?;
    let mut headers = vec![
        ("Content-Type", "application/json; charset=utf-8"),
        ("Accept", "application/json"),
    ];
    if let Some(value) = &auth {
        headers.push(("Authorization", value.as_str()));
    }
    let body = serde_json::to_vec(&body).map_err(|_| Issue::Rejected)?;
    let (status, bytes) = service_http::post_provider_json(
        &server.endpoint,
        &headers,
        body,
        RESPONSE_BYTES,
        cancelled,
    )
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

fn encode(
    server: &ReadingServer,
    texts: &[&str],
    key: &str,
) -> Result<(Value, Option<Zeroizing<String>>), Issue> {
    let auth = |prefix| (!key.is_empty()).then(|| Zeroizing::new(format!("{prefix} {key}")));
    match server.provider.as_str() {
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
        "openAiCompatible" => {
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
            if !server.prompt.is_empty() {
                system.push(' ');
                system.push_str(&server.prompt);
            }
            let user = serde_json::to_string(texts).map_err(|_| Issue::Rejected)?;
            Ok((
                json!({
                    "model":server.model, "temperature":0.2,
                    "messages":[
                        {"role":"system","content":system},
                        {"role":"user","content":user}
                    ]
                }),
                auth("Bearer"),
            ))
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
    content: String,
}

#[derive(Deserialize)]
#[serde(untagged)]
enum ChatOutput {
    List(Vec<String>),
    Object {
        #[serde(alias = "items")]
        translations: Vec<String>,
    },
}

fn decode(provider: &str, data: &[u8], count: usize) -> Result<Vec<String>, Issue> {
    let invalid = |_| Issue::BadResponse;
    let values = match provider {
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
        "openAiCompatible" => {
            let reply = serde_json::from_slice::<Chat>(data).map_err(invalid)?;
            let raw = reply
                .choices
                .first()
                .ok_or(Issue::BadResponse)?
                .message
                .content
                .trim();
            let content = if raw.starts_with("```") {
                raw.split_once('\n')
                    .and_then(|(_, block)| block.strip_suffix("```"))
                    .ok_or(Issue::BadResponse)?
                    .trim()
            } else {
                raw
            };
            match serde_json::from_str::<ChatOutput>(content).map_err(invalid)? {
                ChatOutput::List(values)
                | ChatOutput::Object {
                    translations: values,
                } => values,
            }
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
    }
}
