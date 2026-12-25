use super::*;
use crate::data::{reading_rules, speech_service};
use crate::domain::{
    plugins::{PluginColors, PluginDependency, PluginInterval, PluginTranslation},
    reading_preferences::ReadingServer,
    speech_service::{SpeechProvider, SpeechServer},
};
use serde_json::{Value, value::RawValue};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest<'a> {
    id: String,
    name: String,
    author: String,
    description: String,
    version: u32,
    abi: u32,
    kind: String,
    #[serde(default)]
    dependencies: Vec<PluginDependency>,
    #[serde(borrow)]
    config: &'a RawValue,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Theme {
    light: Value,
    dark: Value,
}

fn colors(mut schema: Value) -> Result<PluginColors, String> {
    let roles = schema.as_object_mut().ok_or(INVALID)?;
    for role in roles.values_mut() {
        let rgb = role
            .as_str()
            .and_then(|v| v.strip_prefix('#'))
            .filter(|s| s.len() == 6 && s.bytes().all(|c| c.is_ascii_hexdigit()))
            .ok_or(INVALID)?;
        let value = u32::from_str_radix(rgb, 16).map_err(|_| INVALID)?;
        *role = Value::from(0xff00_0000 | value);
    }
    serde_json::from_value(schema).map_err(|_| INVALID.into())
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Gradio {
    address: String,
    api_name: String,
    parameters: Vec<Value>,
    speaker: String,
    language: String,
    output_index: i32,
}

fn public_origin(address: &str) -> Result<(), String> {
    let url = validate_public_https_url(address).map_err(|_| INVALID)?;
    if url.origin().ascii_serialization() != address {
        return Err(INVALID.into());
    }
    Ok(())
}

fn speech(raw: &RawValue) -> Result<SpeechServer, String> {
    let input: Gradio = serde_json::from_str(raw.get()).map_err(|_| INVALID)?;
    public_origin(&input.address)?;
    let server = SpeechServer {
        kind: SpeechProvider::Gradio,
        address: input.address.clone(),
        speaker: input.speaker,
        language: input.language,
        model: String::new(),
        speed: 1.0,
        api_name: input.api_name,
        parameters: serde_json::to_string(&input.parameters).map_err(|_| INVALID)?,
        output_index: input.output_index,
        legacy: false,
    };
    let mut draft = speech_service::validate(server).map_err(|_| INVALID)?;
    // Editors take the origin. The speech adapter resolves the method path
    // again when the reader explicitly saves or tests the draft.
    draft.address = input.address;
    Ok(draft)
}

fn translation(raw: &RawValue) -> Result<PluginTranslation, String> {
    let draft: PluginTranslation = serde_json::from_str(raw.get()).map_err(|_| INVALID)?;
    match draft.provider.as_str() {
        "ollama" if draft.endpoint == "http://127.0.0.1:11434" => (),
        "huggingFace" | "libreTranslate" if draft.model.is_empty() => {
            public_origin(&draft.endpoint)?
        }
        "openAi" | "deepSeek" => public_origin(&draft.endpoint)?,
        _ => return Err(INVALID.into()),
    }
    if !draft.model.is_empty() && !label(&draft.model, 128) {
        return Err(INVALID.into());
    }
    // A concrete pair lets the existing adapter validate pair-dependent paths.
    // The pair is not part of the preset and never overwrites a reader setting.
    reading_rules::validate_server(ReadingServer {
        provider: draft.provider.clone(),
        endpoint: draft.endpoint.clone(),
        model: draft.model.clone(),
        source: "en".into(),
        target: "es".into(),
        prompt: String::new(),
        tuning: None,
    })
    .map_err(|_| INVALID)?;
    Ok(draft)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Timer {
    focus_minutes: u32,
    short_break_minutes: u32,
    long_break_minutes: u32,
    rounds: u32,
}

fn timer(raw: &RawValue) -> Result<Vec<PluginInterval>, String> {
    let settings: Timer = serde_json::from_str(raw.get()).map_err(|_| INVALID)?;
    if !(5..=60).contains(&settings.focus_minutes)
        || !(1..=15).contains(&settings.short_break_minutes)
        || !(5..=30).contains(&settings.long_break_minutes)
        || settings.long_break_minutes < settings.short_break_minutes
        || !(1..=12).contains(&settings.rounds)
    {
        return Err(INVALID.into());
    }
    Ok((1..=settings.rounds)
        .map(|round| PluginInterval {
            focus_minutes: settings.focus_minutes,
            rest_minutes: if round == settings.rounds {
                settings.long_break_minutes
            } else {
                settings.short_break_minutes
            },
        })
        .collect())
}

pub fn inspect(bytes: &[u8]) -> Result<PluginItem, String> {
    decode(bytes, None)
}

pub(super) fn decode(bytes: &[u8], channel: Option<&str>) -> Result<PluginItem, String> {
    decode_with_dependencies(bytes, channel).map(|(item, _)| item)
}

pub(super) fn decode_with_dependencies(
    bytes: &[u8],
    channel: Option<&str>,
) -> Result<(PluginItem, Vec<PluginDependency>), String> {
    if bytes.len() > MAX_BYTES {
        return Err(LIMIT.into());
    }
    let raw: Manifest<'_> = serde_json::from_slice(bytes).map_err(|_| INVALID)?;
    dependencies::validate(&raw.id, &raw.dependencies)?;
    let mut info = PluginOffer {
        id: raw.id,
        name: raw.name,
        author: raw.author,
        description: raw.description,
        abi: raw.abi,
        version: raw.version,
        kind: raw.kind,
        package_url: String::new(),
        sha256: sha256_hex(bytes),
        size: bytes.len() as u32,
    };
    metadata(&info)?;
    if let Some(url) = channel {
        info.package_url = package_url(&repository(url)?, &info.id)?;
    }
    let selection_key =
        sha256_hex(format!("{}\n{}", channel.unwrap_or("local"), info.id).as_bytes());
    let mut item = PluginItem {
        info,
        repository_url: channel.map(String::from),
        selection_key,
        enabled: true,
        rollback_version: None,
        timer: Vec::new(),
        light: None,
        dark: None,
        speech: None,
        translation: None,
    };
    match item.info.kind.as_str() {
        "theme" => {
            let theme: Theme = serde_json::from_str(raw.config.get()).map_err(|_| INVALID)?;
            item.light = Some(colors(theme.light)?);
            item.dark = Some(colors(theme.dark)?);
        }
        "timer" => item.timer = timer(raw.config)?,
        "tts" => item.speech = Some(speech(raw.config)?),
        "translation" => item.translation = Some(translation(raw.config)?),
        kind => tools::validate(kind, raw.config)?,

    }
    Ok((item, raw.dependencies))
}
