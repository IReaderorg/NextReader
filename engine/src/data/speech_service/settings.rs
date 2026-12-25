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
            // Studio markers bind scalar JSON values. Keep the template and
            // selected controls separate in persisted profiles and cache keys.
            for item in &mut template {
                match item.as_str() {
                    Some("{studio.instruction}") => {
                        // This value occupies a scalar input, never a URL, a
                        // file name, the passage slot or a JSON expression.
                        let instruction = input.speaker.trim();
                        if instruction.is_empty()
                            || instruction.chars().count() > 96
                            || instruction.chars().any(char::is_control)
                            || instruction.contains(['{', '}'])
                        {
                            return Err("speech.parameters".into());
                        }
                        server.speaker = instruction.to_owned();
                        *item = Value::String(server.speaker.clone());
                    }
                    Some("{studio.voice}") => {
                        let voice = input.speaker.trim();
                        // Bark uses v2/en_speaker_N. This is data, never a URL.
                        if voice.len() > 96 || !voice.split('/').all(token) {
                            return Err("speech.identifier".into());
                        }
                        server.speaker = voice.to_owned();
                        *item = Value::String(server.speaker.clone());
                    }
                    Some("{studio.language}") => {
                        if !token(input.language.trim()) || input.language.trim().len() > 96 {
                            return Err("speech.identifier".into());
                        }
                        server.language = input.language.trim().to_owned();
                        *item = Value::String(server.language.clone());
                    }
                    Some("{studio.speed}") => {
                        if !(0.5..=2.0).contains(&input.speed) {
                            return Err("speech.parameters".into());
                        }
                        server.speed = input.speed;
                        *item = serde_json::json!(server.speed);
                    }
                    _ => {}
                }
            }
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
    fn gradio_studio_binds_scalar_inputs_in_provider_order() {
        let draft = |inputs: &str| SpeechServer {
            kind: Kind::Gradio,
            api_name: "predict".into(),
            parameters: inputs.into(),
            speaker: "en-US-AriaNeural".into(),
            speed: 1.25,
            ..server()
        };
        let edge = check(draft(r#"["{text}","{studio.voice}","{studio.speed}"]"#)).expect("Edge");
        assert_eq!(
            edge.template,
            vec![
                serde_json::json!("{text}"),
                serde_json::json!("en-US-AriaNeural"),
                serde_json::json!(1.25)
            ]
        );
        assert_eq!(check(edge.server).expect("reopen").template, edge.template);
        let bark = check(SpeechServer {
            speaker: "v2/en_speaker_6".into(),
            ..draft(r#"["{text}","{studio.voice}"]"#)
        })
        .expect("Bark");
        assert_eq!(bark.template[1], "v2/en_speaker_6");
        assert_eq!(bark.server.speed, 1.0);
        let omni = check(SpeechServer {
            language: "Auto".into(),
            api_name: "_design_fn".into(),
            ..draft(r#"["{text}","{studio.language}",32,2.0,true,"{studio.speed}","Auto","Auto","Auto","Auto"]"#)
        }).expect("OmniVoice");
        assert_eq!(omni.template[1], "Auto");
        assert_eq!(omni.template[5], 1.25);
        assert!(omni.server.speaker.is_empty());
        assert!(
            check(SpeechServer {
                speed: 2.1,
                ..draft(r#"["{text}","{studio.speed}"]"#)
            })
            .is_err()
        );
        assert!(
            check(SpeechServer {
                speaker: "../private".into(),
                ..draft(r#"["{text}","{studio.voice}"]"#)
            })
            .is_err()
        );
    }

    #[test]
    fn vox_reference_audio_stays_empty_and_nano_needs_only_a_passage() {
        let inputs = r#"["{text}","{studio.instruction}",null,false,"",2.0,false,false]"#;
        let draft = |instruction: &str| SpeechServer {
            kind: Kind::Gradio,
            api_name: "/generate".into(),
            parameters: inputs.into(),
            speaker: instruction.into(),
            ..server()
        };
        let request = check(draft("Calm narrator")).expect("validate speech server");
        assert_eq!(
            request.template,
            vec![
                Value::String("{text}".into()),
                Value::String("Calm narrator".into()),
                Value::Null,
                Value::Bool(false),
                Value::String(String::new()),
                serde_json::json!(2.0),
                Value::Bool(false),
                Value::Bool(false),
            ]
        );
        assert_eq!(
            check(request.server)
                .expect("validate speech server")
                .template,
            request.template
        );
        assert!(check(draft("{text}")).is_err());
        assert!(check(draft(&"x".repeat(97))).is_err());
        let nano = check(SpeechServer {
            parameters: r#"["{text}"]"#.into(),
            ..draft("previous")
        })
        .expect("validate speech server");
        assert_eq!(nano.template, [Value::String("{text}".into())]);
        assert!(nano.server.speaker.is_empty());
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
