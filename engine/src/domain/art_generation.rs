//! Provider model identifiers and the exact prompts shown before generation.
use serde::{Deserialize, Serialize};

#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ArtModel {
    pub provider: String,
    pub address: String,
    pub id: String,
    pub label: String,
    pub requires_key: bool,
    #[serde(default)]
    pub discoverable: bool,
}

pub(crate) const QWEN: &str =
    "https://multimodalart-qwen-image-fast.hf.space/gradio_api/call/infer";
pub(crate) const GOOGLE: &str = "https://generativelanguage.googleapis.com/v1beta/models";
pub(crate) const POLLINATIONS: &str = "https://gen.pollinations.ai/image";
const GOOGLE_NAME: &str = "Google Gemini";
const GOOGLE_CHOICES: &[(&str, &str)] = &[
    ("gemini-2.5-flash-image", "Nano Banana"),
    ("nano-banana-pro-preview", "Nano Banana Pro"),
    ("gemini-3-pro-image-preview", "Gemini 3 Pro Image"),
    ("gemini-2.5-flash-image-preview", "Nano Banana Preview"),
    ("imagen-4.0-ultra-generate-001", "Imagen 4 Ultra"),
    ("imagen-4.0-generate-001", "Imagen 4"),
    ("imagen-4.0-fast-generate-001", "Imagen 4 Fast"),
];
type ProviderChoices<'a> = (&'a str, &'a str, &'a [(&'a str, &'a str)]);
const PROVIDERS: &[ProviderChoices<'_>] = &[
    (
        "Qwen Fast",
        QWEN,
        &[("qwen-image-lightning", "Qwen Image Lightning")],
    ),
    (GOOGLE_NAME, GOOGLE, GOOGLE_CHOICES),
    (
        "Pollinations.ai",
        POLLINATIONS,
        &[
            ("flux", "Flux"),
            ("flux-realism", "Flux Realism"),
            ("flux-anime", "Flux Anime"),
            ("flux-3d", "Flux 3D"),
            ("turbo", "Turbo"),
            ("gptimage", "GPT Image"),
            ("seedream", "Seedream"),
        ],
    ),
];

pub fn models() -> Vec<ArtModel> {
    let mut list = Vec::new();
    for &(provider, address, choices) in PROVIDERS {
        for &(id, label) in choices {
            list.push(choice(provider, address, id.into(), label.into()));
        }
    }
    list
}

fn choice(provider: &str, address: &str, id: String, label: String) -> ArtModel {
    ArtModel {
        provider: provider.into(),
        address: address.into(),
        id,
        label,
        requires_key: address != QWEN,
        discoverable: address == GOOGLE,
    }
}

/// Generation puts the identifier directly into the path before the method.
/// Apply the same restrictions to discovery and to caller-supplied requests.
pub(crate) fn google_method(id: &str) -> Option<&'static str> {
    if id.len() > 128
        || id.contains("..")
        || !id
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"-_.".contains(&c))
        || !id.as_bytes().last().is_some_and(u8::is_ascii_alphanumeric)
    {
        return None;
    }
    if id.starts_with("imagen-") && id.split('-').any(|part| part == "generate") {
        Some("predict")
    } else if id == "nano-banana"
        || id.starts_with("nano-banana-")
        || (id.starts_with("gemini-")
            && (id.split('-').any(|part| part == "image") || id.contains("-nano-banana")))
    {
        Some("generateContent")
    } else {
        None
    }
}

pub(crate) fn google_choices(rows: impl Iterator<Item = (String, String)>) -> Vec<ArtModel> {
    let mut list = rows
        .map(|(id, name)| {
            let label = GOOGLE_CHOICES
                .iter()
                .find(|(known, _)| *known == id)
                .map_or(name, |(_, label)| (*label).into());
            choice(GOOGLE_NAME, GOOGLE, id, label)
        })
        .collect::<Vec<_>>();
    // Keep service order within each IReader priority group.
    list.sort_by_cached_key(|model| {
        let label = model.label.to_ascii_lowercase();
        let id = &model.id;
        if id.contains("nano-banana") || label.contains("nano banana") {
            0
        } else if id.contains("banana") || label.contains("banana") {
            1
        } else if id.contains("-image") {
            2
        } else if id.starts_with("imagen-4") {
            if id.contains("ultra") {
                3
            } else if id.contains("fast") {
                5
            } else {
                4
            }
        } else {
            6
        }
    });
    list.truncate(64);
    list
}

pub(crate) fn supports(address: &str, model: &str) -> bool {
    if address == GOOGLE {
        return google_method(model).is_some();
    }
    PROVIDERS.iter().any(|(_, endpoint, choices)| {
        *endpoint == address && choices.iter().any(|(id, _)| *id == model)
    })
}

pub fn prompt(
    address: &str,
    character: &str,
    book: &str,
    style: &str,
    input: &str,
) -> Result<String, String> {
    let input = input.trim();
    let character = character.trim();
    let book = book.trim();
    if character.encode_utf16().count() > 256
        || book.encode_utf16().count() > 512
        || input.len() > 12_000
        || !matches!(
            style,
            "digital art"
                | "anime"
                | "realistic portrait"
                | "fantasy illustration"
                | "watercolor"
                | "oil painting"
                | ""
        )
    {
        return Err("art.invalid".into());
    }
    let text = if character.is_empty() && book.is_empty() {
        // The chapter workflow already produced an editable prompt.
        input.to_owned()
    } else if character.is_empty() || book.is_empty() {
        return Err("art.invalid".into());
    } else if address == QWEN {
        let mut text = if input.is_empty() {
            format!("{character} from {book}")
        } else {
            input.to_owned()
        };
        if !style.is_empty() && !text.to_lowercase().contains(style) {
            text.push_str(", ");
            text.push_str(style);
        }
        format!("{text}, high quality, detailed, professional")
    } else if address == POLLINATIONS {
        format!(
            "{style} portrait of {character} from the book {book}. {input}, highly detailed, professional illustration"
        )
    } else {
        format!(
            "{style} portrait of {character} from the book \"{book}\". {input} High quality, detailed, character portrait, book illustration style."
        )
    };
    if text.is_empty() || text.contains('\0') || text.encode_utf16().count() > 3000 {
        return Err("art.invalid".into());
    }
    Ok(text)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn image_actions_are_confined_to_google_and_a_single_safe_model_segment() {
        for model in models() {
            assert!(supports(&model.address, &model.id));
            assert_eq!(model.discoverable, model.address == GOOGLE);
        }
        for id in [
            "nano-banana-3-preview",
            "gemini-3.1-flash-image-preview",
            "imagen-4.1-fast-generate-002",
        ] {
            assert!(supports(GOOGLE, id));
            assert!(!supports(QWEN, id));
            assert!(!supports(POLLINATIONS, id));
            assert!(!supports("https://images.example", id));
        }
        for id in [
            "gemini-2.5-flash",
            "gemini-3-imagery",
            "imagen-3.0-upscale-001",
            "gemini-../image",
            "gemini-secret:image",
            "nano-banana?key=a",
            "gemini-image#fragment",
            "imagen-3.0-generate%2fother",
            "gemini-3-image:generateContent",
            "nano-banana/preview",
        ] {
            assert!(!supports(GOOGLE, id));
        }
    }
}
