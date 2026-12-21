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
}

pub(crate) const QWEN: &str = "https://multimodalart-qwen-image-fast.hf.space/gradio_api/call/infer";
pub(crate) const GOOGLE: &str = "https://generativelanguage.googleapis.com/v1beta/models";
pub(crate) const POLLINATIONS: &str = "https://gen.pollinations.ai/image";
const PROVIDERS: &[(&str, &str, &[(&str, &str)])] = &[
    ("Qwen Fast", QWEN, &[("qwen-image-lightning", "Qwen Image Lightning")]),
    ("Google Gemini", GOOGLE, &[
        ("gemini-2.5-flash-image", "Nano Banana"),
        ("nano-banana-pro-preview", "Nano Banana Pro"),
        ("gemini-3-pro-image-preview", "Gemini 3 Pro Image"),
        ("gemini-2.5-flash-image-preview", "Nano Banana Preview"),
        ("imagen-4.0-ultra-generate-001", "Imagen 4 Ultra"),
        ("imagen-4.0-generate-001", "Imagen 4"),
        ("imagen-4.0-fast-generate-001", "Imagen 4 Fast"),
    ]),
    ("Pollinations.ai", POLLINATIONS, &[
        ("flux", "Flux"), ("flux-realism", "Flux Realism"), ("flux-anime", "Flux Anime"),
        ("flux-3d", "Flux 3D"), ("turbo", "Turbo"), ("gptimage", "GPT Image"),
        ("seedream", "Seedream"),
    ]),
];

pub fn models() -> Vec<ArtModel> {
    let mut list = Vec::new();
    for &(provider, address, choices) in PROVIDERS {
        for &(id, label) in choices {
            list.push(ArtModel {
                provider: provider.into(), address: address.into(),
                id: id.into(), label: label.into(), requires_key: address != QWEN,
            });
        }
    }
    list
}

pub(crate) fn supports(address: &str, model: &str) -> bool {
    PROVIDERS.iter().any(|(_, endpoint, choices)| {
        *endpoint == address && choices.iter().any(|(id, _)| *id == model)
    })
}

pub fn prompt(
    address: &str, character: &str, book: &str, style: &str, input: &str,
) -> Result<String, String> {
    let input = input.trim();
    let character = character.trim();
    let book = book.trim();
    if character.encode_utf16().count() > 256 || book.encode_utf16().count() > 512
        || input.len() > 12_000 || !matches!(style, "digital art" | "anime" | "realistic portrait"
            | "fantasy illustration" | "watercolor" | "oil painting" | "") {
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
        format!("{style} portrait of {character} from the book {book}. {input}, highly detailed, professional illustration")
    } else {
        format!("{style} portrait of {character} from the book \"{book}\". {input} High quality, detailed, character portrait, book illustration style.")
    };
    if text.is_empty() || text.contains('\0') || text.encode_utf16().count() > 3000 {
        return Err("art.invalid".into());
    }
    Ok(text)
}
