use super::{Kind, SpeechServer, gradio, service_http};
use serde_json::Value;

pub(super) struct Checked {
    pub server: SpeechServer,
    pub template: Vec<Value>,
}

pub(super) fn token(value: &str) -> bool {
    (1..=128).contains(&value.len())
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-'))
}

pub(super) fn identifier(value: &str, fallback: &str, error: &str) -> Result<String, String> {
    if value.len() > 3 * 96 {
        return Err(error.into());
    }
    let value = value.trim();
    if value.is_empty() {
        return Ok(fallback.to_owned());
    }
    if value.len() > 96
        || value.contains("..")
        || !value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"_.: -".contains(&c))
    {
        return Err(error.into());
    }
    Ok(value.to_owned())
}

/// Discard unused provider fields. A profile can be switched to another kind
/// without carrying old language, model or template values into its request.
pub(super) fn check(input: SpeechServer) -> Result<Checked, String> {
    if input.address.len() > 1536 {
        return Err("speech.endpoint".into());
    }
    let mut server = SpeechServer {
        kind: input.kind,
        address: String::new(),
        speaker: String::new(),
        language: String::new(),
        model: String::new(),
        speed: 1.0,
        api_name: String::new(),
        parameters: r#"["{text}"]"#.into(),
        output_index: 0,
        legacy: false,
    };
    let mut template = Vec::new();
    let path = match input.kind {
        Kind::Coqui => {
            server.speaker = identifier(&input.speaker, "", "speech.identifier")?;
            server.language = identifier(&input.language, "", "speech.identifier")?;
            "/api/tts".to_owned()
        }
        Kind::Piper => {
            server.speaker = identifier(&input.speaker, "", "speech.identifier")?;
            "/".to_owned()
        }
        Kind::Openai => {
            server.model = identifier(&input.model, "kokoro", "speech.model")?;
            server.speaker = identifier(&input.speaker, "af_heart", "speech.identifier")?;
            if !(0.25..=4.0).contains(&input.speed) {
                return Err("speech.speed".into());
            }
            server.speed = input.speed;
            "/v1/audio/speech".to_owned()
        }
        Kind::Gradio => {
            if input.api_name.len() > 3 * 129 {
                return Err("speech.method".into());
            }
            let name = input.api_name.trim();
            let name = name.strip_prefix('/').unwrap_or(name);
            if !token(name) || !(0..=31).contains(&input.output_index) {
                return Err("speech.method".into());
            }
            template = gradio::template(&input.parameters)?;
            server.api_name = name.to_owned();
            server.parameters = input.parameters.trim().to_owned();
            server.legacy = input.legacy;
            server.output_index = input.output_index;
            format!("{}/call/{name}", gradio::root(input.legacy))
        }
    };
    server.address =
        service_http::trusted_endpoint(&input.address, &path).map_err(|_| "speech.endpoint")?;
    Ok(Checked { server, template })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn server() -> SpeechServer {
        SpeechServer {
            kind: Kind::Openai,
            address: "https://voice.example/".into(),
            model: String::new(),
            speaker: String::new(),
            language: String::new(),
            speed: 1.0,
            api_name: "speak".into(),
            parameters: r#"["{text}"]"#.into(),
            output_index: 0,
            legacy: false,
        }
    }

    #[test]
    fn provider_specific_limits_and_sanitized_defaults() {
        for speed in [f64::NAN, f64::INFINITY, 0.249, 4.001] {
            assert!(matches!(check(SpeechServer{speed,..server()}), Err(e) if e=="speech.speed"));
        }
        for speed in [0.25, 4.0] {
            assert_eq!(
                check(SpeechServer { speed, ..server() })
                    .expect("valid")
                    .server
                    .speed,
                speed
            );
        }
        for invalid in ["x/../y".to_string(), "x".repeat(97), "a\nb".into()] {
            assert!(
                matches!(check(SpeechServer{model:invalid.clone(),..server()}),Err(e) if e=="speech.model")
            );
            assert!(
                matches!(check(SpeechServer{kind:Kind::Coqui,language:invalid,..server()}),Err(e) if e=="speech.identifier")
            );
        }
        for output_index in [-1, 32] {
            assert!(
                matches!(check(SpeechServer{kind:Kind::Gradio,output_index,..server()}),Err(e) if e=="speech.method")
            );
        }
        let piper = check(SpeechServer {
            kind: Kind::Piper,
            model: "ignored".into(),
            ..server()
        })
        .expect("piper");
        assert_eq!(piper.server.model, "");
        assert_eq!(piper.server.api_name, "");
    }
}
