//! Read the text layer, embedded JPEG cover/page images, and scanned-page
//! inspection diagnostics. PDF actions, links and attachments stay inert.
use super::cover;
use super::local::read_book;
use crate::domain::{Chapter, Manuscript};
use lopdf::{DecompressError, Document, Error, LoadOptions, Object, ObjectId, decode_text_string};
use std::collections::HashSet;
use std::fs::File;
use std::sync::Mutex;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PdfInspection {
    pub page_count: u32,
    pub text_pages: u32,
    pub image_only_pages: u32,
    pub has_cover_image: bool,
}

const MIB: usize = 1024 * 1024;
pub(super) const MAX_FILE: u64 = 32 * 1024 * 1024;
const MAX_PAGES: usize = 2048;
const MAX_STREAM: usize = 4 * MIB;
const MAX_TEXT: usize = 32 * MIB;
const INVALID: &str = "Cannot read this PDF. It is damaged or uses an unsupported format.";
const ENCRYPTED: &str = "This PDF is encrypted. Please import a copy without password protection.";
const LIMIT: &str = "This PDF exceeds the import limits.";

// The bridge already runs off the UI thread. Admit one PDF parser at a time and
// give it a dedicated stack. The caller sees a failed import if parsing unwinds.
pub(super) fn load(file: File, fallback: String) -> Result<Manuscript, String> {
    static WORKER: Mutex<()> = Mutex::new(());
    let _slot = WORKER.lock().map_err(|_| "PDF import is unavailable.")?;
    std::thread::Builder::new()
        .name("pdf-import".into())
        .stack_size(4 * MIB)
        .spawn(move || parse(&read_book(file, MAX_FILE)?, fallback))
        .map_err(|_| "Could not start PDF import.")?
        .join()
        .map_err(|_| INVALID)?
}

fn pdf_error(err: Error) -> String {
    match err {
        Error::Decryption(_) | Error::InvalidPassword | Error::AlreadyEncrypted => ENCRYPTED,
        Error::Decompress(DecompressError::MemoryLimitExceeded { .. }) => LIMIT,
        _ => INVALID,
    }
    .into()
}

fn metadata(doc: &Document, key: &[u8]) -> Option<String> {
    let id = doc.trailer.get(b"Info").ok()?.as_reference().ok()?;
    let value = doc.get_dictionary(id).ok()?.get_deref(key, doc).ok()?;
    let raw = decode_text_string(value).ok()?;
    let value = raw.trim();
    (!value.is_empty() && value.len() <= 4096 && !value.contains('\0')).then(|| value.to_owned())
}

fn pages(doc: &Document) -> Result<usize, String> {
    let tree = doc
        .catalog()
        .and_then(|c| c.get_deref(b"Pages", doc))
        .and_then(|p| p.as_dict())
        .map_err(pdf_error)?;
    let expected = tree
        .get(b"Count")
        .and_then(|c| c.as_i64())
        .map_err(pdf_error)?;
    if expected <= 0 {
        return Err("This PDF contains no pages.".into());
    }
    if expected > MAX_PAGES as i64 {
        return Err(LIMIT.into());
    }
    let mut seen = HashSet::new();
    for id in doc.page_iter() {
        if !seen.insert(id) || seen.len() > expected as usize || doc.get_dictionary(id).is_err() {
            return Err(INVALID.into());
        }
    }
    if seen.len() != expected as usize {
        return Err(INVALID.into());
    }
    Ok(seen.len())
}

fn check_time(start: Instant) -> Result<(), String> {
    if start.elapsed() > Duration::from_secs(30) {
        return Err("PDF import took too long.".into());
    }
    Ok(())
}

fn page_image_streams(doc: &Document, page_id: ObjectId) -> Vec<(bool, Vec<u8>)> {
    let Ok(page_dict) = doc.get_dictionary(page_id) else {
        return Vec::new();
    };
    let Ok(resources) = page_dict
        .get_deref(b"Resources", doc)
        .and_then(Object::as_dict)
    else {
        return Vec::new();
    };
    let Ok(xobjects) = resources
        .get_deref(b"XObject", doc)
        .and_then(Object::as_dict)
    else {
        return Vec::new();
    };
    let mut images = Vec::new();
    for (_name, obj) in xobjects.iter() {
        let stream = match obj {
            Object::Reference(id) => doc.get_object(*id).ok().and_then(|o| o.as_stream().ok()),
            Object::Stream(s) => Some(s),
            _ => None,
        };
        let Some(stream) = stream else {
            continue;
        };
        let is_image = stream
            .dict
            .get_deref(b"Subtype", doc)
            .ok()
            .and_then(|v| v.as_name().ok())
            .is_some_and(|n| n == b"Image");
        if !is_image {
            continue;
        }
        let is_jpeg = match stream.dict.get_deref(b"Filter", doc).ok() {
            Some(Object::Name(n)) => n == b"DCTDecode",
            Some(Object::Array(arr)) => arr
                .iter()
                .any(|item| matches!(item, Object::Name(n) if n == b"DCTDecode")),
            _ => false,
        };
        if is_jpeg && !stream.content.is_empty() && stream.content.len() <= MAX_STREAM {
            images.push((true, stream.content.clone()));
        } else {
            images.push((false, Vec::new()));
        }
    }
    images
}

fn extract_cover_image(doc: &Document) -> Option<Vec<u8>> {
    let first_page_id = doc.page_iter().next()?;
    for (is_jpeg, raw) in page_image_streams(doc, first_page_id) {
        if is_jpeg && let Ok(normalized) = cover::thumbnail(&raw) {
            return Some(normalized);
        }
    }
    None
}

/// Inspects a PDF buffer for text-layer vs. scanned image-only page counts
/// and embedded cover imagery (for pre-import OCR diagnostics).
pub fn inspect_pdf_pages(bytes: &[u8]) -> Result<PdfInspection, String> {
    let start = Instant::now();
    if !bytes.starts_with(b"%PDF-") || !bytes.trim_ascii_end().ends_with(b"%%EOF") {
        return Err(INVALID.into());
    }
    let options = LoadOptions {
        strict: true,
        ..LoadOptions::with_max_decompressed_size(MAX_STREAM)
    };
    let doc = Document::load_mem_with_options(bytes, options).map_err(pdf_error)?;
    if doc.is_encrypted() || doc.was_encrypted() {
        return Err(ENCRYPTED.into());
    }
    if doc.objects.len() > 100_000 {
        return Err(LIMIT.into());
    }
    let count = pages(&doc)?;
    let page_ids: Vec<ObjectId> = doc.page_iter().collect();
    let mut text_pages = 0u32;
    let mut image_only_pages = 0u32;
    for (idx, page_id) in page_ids.iter().enumerate() {
        check_time(start)?;
        let raw = doc
            .extract_text_with_limit(&[(idx + 1) as u32], MAX_STREAM)
            .map_err(pdf_error)?;
        let has_text = raw
            .chars()
            .any(|c| !c.is_whitespace() && !c.is_control() && c != '\u{fffd}');
        if has_text {
            text_pages += 1;
        } else if !page_image_streams(&doc, *page_id).is_empty() {
            image_only_pages += 1;
        }
    }
    let has_cover_image = extract_cover_image(&doc).is_some();
    Ok(PdfInspection {
        page_count: count as u32,
        text_pages,
        image_only_pages,
        has_cover_image,
    })
}

/// Extracts bounded embedded JPEG page images from 1-based [page_number] for
/// visual display or external OCR processing.
pub fn extract_page_images(bytes: &[u8], page_number: u32) -> Result<Vec<Vec<u8>>, String> {
    if page_number == 0 {
        return Err("PDF page numbers are 1-based.".into());
    }
    if !bytes.starts_with(b"%PDF-") || !bytes.trim_ascii_end().ends_with(b"%%EOF") {
        return Err(INVALID.into());
    }
    let options = LoadOptions {
        strict: true,
        ..LoadOptions::with_max_decompressed_size(MAX_STREAM)
    };
    let doc = Document::load_mem_with_options(bytes, options).map_err(pdf_error)?;
    if doc.is_encrypted() || doc.was_encrypted() {
        return Err(ENCRYPTED.into());
    }
    let _ = pages(&doc)?;
    let page_id = doc
        .page_iter()
        .nth((page_number - 1) as usize)
        .ok_or_else(|| "Requested PDF page does not exist.".to_string())?;
    Ok(page_image_streams(&doc, page_id)
        .into_iter()
        .filter_map(|(is_jpeg, data)| (is_jpeg && !data.is_empty()).then_some(data))
        .collect())
}

fn parse(bytes: &[u8], fallback: String) -> Result<Manuscript, String> {
    let start = Instant::now();
    if !bytes.starts_with(b"%PDF-") || !bytes.trim_ascii_end().ends_with(b"%%EOF") {
        return Err(INVALID.into());
    }
    let options = LoadOptions {
        strict: true,
        ..LoadOptions::with_max_decompressed_size(MAX_STREAM)
    };
    let doc = Document::load_mem_with_options(bytes, options).map_err(pdf_error)?;
    if doc.is_encrypted() || doc.was_encrypted() {
        return Err(ENCRYPTED.into());
    }
    if doc.objects.len() > 100_000 {
        return Err(LIMIT.into());
    }
    let count = pages(&doc)?;
    // Match IReader's desktop chapter boundaries, with one-based page labels.
    let group = match count {
        1..=10 => count,
        11..=50 => 5,
        51..=100 => 10,
        101..=500 => 20,
        _ => 50,
    };
    let mut chapters = Vec::new();
    let mut remaining = MAX_TEXT;
    for first in (1..=count).step_by(group) {
        let last = (first + group - 1).min(count);
        let mut body = String::new();
        for page in first..=last {
            check_time(start)?;
            let raw = doc
                .extract_text_with_limit(&[page as u32], MAX_STREAM)
                .map_err(pdf_error)?;
            let cleaned = raw.replace(|c: char| c.is_control() && c != '\n', " ");
            let text = cleaned.trim();
            if !text.chars().any(|c| !c.is_whitespace() && c != '\u{fffd}') {
                continue;
            }
            remaining = remaining.checked_sub(text.len() + 2).ok_or(LIMIT)?;
            if !body.is_empty() {
                body.push_str("\n\n");
            }
            body.push_str(text);
        }
        if body.is_empty() {
            continue;
        }
        let title = if count == group {
            "Full Document".into()
        } else {
            format!("Pages {first}-{last}")
        };
        chapters.push(Chapter { title, text: body });
    }
    check_time(start)?;
    if chapters.is_empty() {
        return Err("No readable text found. Run OCR on scanned PDFs before importing.".into());
    }
    let cover = extract_cover_image(&doc);
    Ok(Manuscript {
        title: metadata(&doc, b"Title").unwrap_or(fallback),
        author: metadata(&doc, b"Author").unwrap_or_default(),
        chapters,
        cover,
    })
}
