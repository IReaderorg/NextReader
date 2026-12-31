//! Assemble one complete chapter on its existing worker. References, cookies,
//! request headers and installation state never enter the returned payload.
use super::{
    HttpTransport, SourceContext, SourceInstaller, WasmChapterPageContent, check_linked_origin,
    source_guard, validate_public_https_url,
};
use crate::data::cover;
use crate::domain::linked::MAX_DOWNLOAD_BYTES;
use omnira_source_host::http::{DEFAULT_MAX_COVER_BYTES, HttpBroker, RawHttpResponse};
use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

pub(in crate::data) const MAX_PARTS: usize = 8192;
pub(in crate::data) const MAX_IMAGES: usize = 128;
pub(in crate::data) const MAX_ALT: usize = 4096;
const MAX_WIRE: usize = 16 * 1024 * 1024;
pub(in crate::data) const MAX_STORED: usize = 16 * 1024 * 1024;
pub(in crate::data) const MAX_PIXELS: u64 = 16 * 1024 * 1024;

pub(crate) struct ChapterParts {
    /// Existing v1 body, including exact double-newline separators.
    pub text: String,
    /// Original order. Images may be contiguous and the body may be empty.
    pub images: Vec<ChapterImage>,
}

pub(crate) struct ChapterImage {
    /// Zero-based index in the original guest response, including blank parts.
    pub sequence: u32,
    /// UTF-8 bytes preceding this image in ChapterParts.text. Equal offsets
    /// are ordered by sequence. A following separator belongs to the suffix.
    pub text_offset: u32,
    pub alt: Option<String>,
    pub width: u32,
    pub height: u32,
    pub png: Arc<[u8]>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Failure {
    Changed,
    Invalid,
    Network,
    Limit,
    Cancelled,
}

#[derive(Clone, Copy)]
pub(crate) struct Access<'a> {
    pub dir: &'a str,
    pub source_id: &'a str,
    pub expected_sha256: &'a str,
    pub chapter_key: &'a str,
    pub transport: &'a dyn HttpTransport,
    pub current: &'a (dyn Fn() -> bool + Sync),
}

struct Reference {
    sequence: u32,
    text_offset: u32,
    url: String,
    alt: Option<String>,
}

// Visit the original order before the offline text join loses the distinction
// between plain text and HTML. A streaming plan does not acquire download rights.
pub(super) enum Piece<'a> {
    Text {
        value: &'a str,
        html: bool,
    },
    Image {
        url: String,
        path: &'a str,
        alt: Option<String>,
    },
}

pub(super) fn visit(
    pages: Vec<WasmChapterPageContent>,
    image_limit: usize,
    mut emit: impl FnMut(u32, Piece<'_>) -> Result<(), Failure>,
) -> Result<(), Failure> {
    if pages.len() > MAX_PARTS {
        return Err(Failure::Limit);
    }
    let mut images = 0;
    for (sequence, page) in pages.into_iter().enumerate() {
        match page.kind.as_str() {
            "text" | "html" if page.url.is_none() && page.alt.is_none() => {
                let plain = page
                    .text
                    .as_deref()
                    .map(str::trim)
                    .filter(|s| !s.is_empty());
                let html = page.kind == "html" || plain.is_none();
                if let Some(value) = plain.or_else(|| {
                    page.html
                        .as_deref()
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                }) {
                    emit(sequence as u32, Piece::Text { value, html })?;
                }
            }
            "image_url" if page.text.is_none() && page.html.is_none() => {
                if images >= image_limit || page.alt.as_ref().is_some_and(|s| s.len() > MAX_ALT) {
                    return Err(Failure::Limit);
                }
                let raw_url = page.url.ok_or(Failure::Invalid)?;
                let trimmed = raw_url.trim();
                let url = if let Some(rest) = trimmed.strip_prefix("//") {
                    format!("https://{rest}")
                } else if trimmed
                    .get(..7)
                    .is_some_and(|prefix| prefix.eq_ignore_ascii_case("http://"))
                {
                    format!("https://{}", &trimmed[7..])
                } else {
                    trimmed.to_owned()
                };
                let parsed = validate_public_https_url(&url).map_err(|_| Failure::Invalid)?;
                // Some sites copy signed locations into the alternative text.
                let alt = page
                    .alt
                    .filter(|s| !s.trim().is_empty() && !s.contains("://"));
                emit(
                    sequence as u32,
                    Piece::Image {
                        path: parsed.path(),
                        url,
                        alt,
                    },
                )?;
                images += 1;
            }
            _ => return Err(Failure::Invalid),
        }
    }
    Ok(())
}

fn plan(pages: Vec<WasmChapterPageContent>) -> Result<(String, Vec<Reference>), Failure> {
    let mut text = String::new();
    let mut images = Vec::new();
    visit(pages, MAX_IMAGES, |sequence, piece| {
        match piece {
            Piece::Text { value, .. } => {
                let separator = if text.is_empty() { "" } else { "\n\n" };
                if value.len() > MAX_DOWNLOAD_BYTES.saturating_sub(text.len() + separator.len()) {
                    return Err(Failure::Limit);
                }
                text.push_str(separator);
                text.push_str(value);
            }
            Piece::Image { url, alt, .. } => images.push(Reference {
                sequence,
                text_offset: text.len() as u32,
                url,
                alt,
            }),
        }
        Ok(())
    })?;
    if text.is_empty() && images.is_empty() {
        return Err(Failure::Invalid);
    }
    Ok((text, images))
}

/// Manual chapter capture cannot fetch missing image assets or install a
/// partial mixed chapter. Return only the guest's plain, bounded prose.
pub(super) fn captured_text(
    url: &str,
    mut pages: Vec<WasmChapterPageContent>,
) -> Result<String, String> {
    if pages.len() > MAX_PARTS {
        return Err("source.limit".into());
    }
    for page in &mut pages {
        if page.kind == "image_url" {
            return Err("source.unsupported".into());
        }
        if let Some(html) = page.html.take().filter(|html| !html.trim().is_empty()) {
            let (_, lines) = omnira_source_host::page::Document::review_plain(url, &html)?;
            page.kind = "text".into();
            page.text = Some(lines.join("\n\n"));
        }
    }
    let (text, _) = plan(pages).map_err(|error| match error {
        Failure::Limit => "source.limit",
        _ => "source.invalid_response",
    })?;
    Ok(text)
}

#[cfg(feature = "cli-dev")]
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChapterImagePlacement {
    sequence: u32,
    text_offset: u32,
    alt: Option<String>,
}

/// Stop before asset resolution. Check the same page structure, body and
/// source origins without exposing signed image locations or opening sockets.
#[cfg(feature = "cli-dev")]
pub fn reader_chapter(
    pages: Vec<omnira_source_sdk::protocol::ChapterPageContent>,
    policy: &super::NetworkPolicy,
) -> Result<(String, Vec<ChapterImagePlacement>), String> {
    let (text, references) = plan(super::chapter_pages(pages)).map_err(|error| match error {
        Failure::Limit => "source.limit",
        _ => "source.invalid_response",
    })?;
    if !text.is_empty() {
        crate::domain::linked::validate_text(&text).map_err(|_| "source.invalid_response")?;
    }
    let mut images = Vec::with_capacity(references.len());
    for image in references {
        policy
            .validate_cached_response(&image.url, "")
            .map_err(|_| "source.permission")?;
        images.push(ChapterImagePlacement {
            sequence: image.sequence,
            text_offset: image.text_offset,
            alt: image.alt,
        });
    }
    Ok((text, images))
}

impl Access<'_> {
    fn active(&self) -> Result<(), Failure> {
        if (self.current)() {
            Ok(())
        } else {
            Err(Failure::Cancelled)
        }
    }

    fn session(&self, verify_binary: bool) -> Result<(String, SourceContext), Failure> {
        // Never call current() or the socket transport while holding this guard.
        let _guard = source_guard();
        let (revision, mut context) = SourceInstaller::new(self.dir)
            .cover_session(
                self.source_id,
                Some(self.expected_sha256),
                self.chapter_key,
                verify_binary,
            )
            .map_err(|_| Failure::Changed)?;
        check_linked_origin(self.chapter_key, &context.policy.approved_origins)
            .map_err(|_| Failure::Changed)?;
        // HttpBroker::fetch_cover also accepts cover grants on redirects.
        // No such grants may be present for a required chapter asset.
        context.policy.cover_origins.clear();
        Ok((revision, context))
    }
}

struct Wire {
    calls: u32,
    bytes: usize,
    failure: Option<Failure>,
}

struct Checked<'a> {
    access: Access<'a>,
    revision: String,
    origin: url::Origin,
    deadline: Instant,
    wire: Mutex<Wire>,
}

impl Checked<'_> {
    fn remaining(&self) -> Result<Duration, Failure> {
        self.deadline
            .checked_duration_since(Instant::now())
            .filter(|t| !t.is_zero())
            .ok_or(Failure::Limit)
    }

    fn check(&self, verify_binary: bool) -> Result<(), Failure> {
        self.remaining()?;
        self.access.active()?;
        if self.access.session(verify_binary)?.0 != self.revision {
            return Err(Failure::Changed);
        }
        self.remaining()?;
        Ok(())
    }

    fn fetch(&self, context: &mut SourceContext, url: &str) -> Result<Vec<u8>, Failure> {
        self.check(false)?;
        let limits = &context.limits;
        #[cfg(not(test))]
        const ALLOW_PUBLIC_COVER_CDNS: bool = true;
        #[cfg(test)]
        const ALLOW_PUBLIC_COVER_CDNS: bool = false;
        HttpBroker::new(self, &context.policy, &mut context.cookies)
            .with_limits(
                self.remaining()?,
                limits.max_response_bytes,
                limits.max_redirects,
            )
            .with_user_agent(context.user_agent.as_deref())
            .with_public_cover_redirects(ALLOW_PUBLIC_COVER_CDNS)
            .fetch_cover(url)
            .map_err(|_| {
                self.wire
                    .lock()
                    .ok()
                    .and_then(|wire| wire.failure)
                    .unwrap_or(Failure::Invalid)
            })
    }
}

impl HttpTransport for Checked<'_> {
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        let result = (|| {
            self.check(false)?;
            let cap = {
                let mut wire = self.wire.lock().map_err(|_| Failure::Changed)?;
                wire.calls = wire.calls.checked_sub(1).ok_or(Failure::Limit)?;
                wire.bytes.min(max_bytes).min(DEFAULT_MAX_COVER_BYTES)
            };
            if cap == 0 {
                return Err(Failure::Limit);
            }
            // Even another approved origin must not receive reader credentials.
            let public;
            let headers = if url.origin() == self.origin {
                headers
            } else {
                public = headers
                    .iter()
                    .filter(|(k, _)| {
                        !k.eq_ignore_ascii_case("cookie")
                            && !k.eq_ignore_ascii_case("authorization")
                    })
                    .cloned()
                    .collect::<Vec<_>>();
                &public
            };
            let response = self.access.transport.send_once(
                url,
                method,
                headers,
                body,
                timeout.min(self.remaining()?),
                cap,
            );
            self.check(false)?;
            let response = response.map_err(|_| Failure::Network)?;
            if response.body.len() > cap {
                return Err(Failure::Limit);
            }
            {
                let mut wire = self.wire.lock().map_err(|_| Failure::Changed)?;
                wire.bytes = wire
                    .bytes
                    .checked_sub(response.body.len())
                    .ok_or(Failure::Limit)?;
            }
            if response.status == 206
                || response
                    .headers
                    .iter()
                    .any(|(name, _)| name.eq_ignore_ascii_case("content-range"))
            {
                return Err(Failure::Invalid);
            }
            if !matches!(response.status, 200 | 301 | 302 | 303 | 307 | 308) {
                return Err(Failure::Network);
            }
            Ok(response)
        })();
        result.map_err(|failure| {
            if let Ok(mut wire) = self.wire.lock() {
                wire.failure = Some(failure);
            }
            "chapter.asset".to_owned()
        })
    }
}

struct Remaining {
    bytes: usize,
    pixels: u64,
}

impl Remaining {
    fn charge(&mut self, bytes: usize, pixels: u64) -> Result<(), Failure> {
        let bytes = self.bytes.checked_sub(bytes).ok_or(Failure::Limit)?;
        let pixels = self.pixels.checked_sub(pixels).ok_or(Failure::Limit)?;
        *self = Self { bytes, pixels };
        Ok(())
    }
}

pub(in crate::data) struct Asset {
    pub png: Arc<[u8]>,
    pub width: u32,
    pub height: u32,
}

impl Asset {
    /// Normalize both newly fetched assets and portable archive pages through
    /// the same bounded static decoder. Never retain embedded image metadata.
    pub(in crate::data) fn decode(raw: &[u8], bytes: usize, pixels: u64) -> Result<Self, Failure> {
        Self::decode_with(raw, bytes, pixels, |_| ()).map(|(asset, ())| asset)
    }

    /// Only local file identity depends on the rendered pixels. Calculate it
    /// from the same buffer as the static PNG without decoding a second time.
    pub(in crate::data) fn decode_local(
        raw: &[u8],
        bytes: usize,
        pixels: u64,
    ) -> Result<(Self, [u8; 32]), Failure> {
        Self::decode_with(raw, bytes, pixels, local_pixels)
    }

    fn decode_with<T>(
        raw: &[u8],
        bytes: usize,
        pixels: u64,
        inspect: impl FnOnce(&image::RgbaImage) -> T,
    ) -> Result<(Self, T), Failure> {
        cover::with_image(raw, |image| {
            Ok(encode(image, &Remaining { bytes, pixels }, inspect))
        })
        .map_err(|_| Failure::Invalid)?
    }
}

/// Row-major, straight-alpha RGBA8. Preserve all four channels, including
/// RGB at zero alpha. PNG metadata, palette layout and compression may vary.
pub(in crate::data) fn local_pixels(image: &image::RgbaImage) -> [u8; 32] {
    use sha2::{Digest, Sha256};
    Sha256::new()
        .chain_update(image.width().to_be_bytes())
        .chain_update(image.height().to_be_bytes())
        .chain_update(image.as_raw())
        .finalize()
        .into()
}

fn encode<T>(
    image: image::DynamicImage,
    remaining: &Remaining,
    inspect: impl FnOnce(&image::RgbaImage) -> T,
) -> Result<(Asset, T), Failure> {
    let (width, height) = (image.width(), image.height());
    let pixels = u64::from(width) * u64::from(height);
    if pixels > remaining.pixels {
        return Err(Failure::Limit);
    }
    let rgba = image.into_rgba8();
    let result = inspect(&rgba);
    let buffer = cover::bounded_png(rgba, remaining.bytes.min(DEFAULT_MAX_COVER_BYTES))
        .map_err(|_| Failure::Limit)?;
    Ok((
        Asset {
            png: buffer.into(),
            width,
            height,
        },
        result,
    ))
}

/// Run on a bounded worker after obtaining the guest's complete ordered reply.
/// The caller still owns the final installation and job check at commit time.
pub(crate) fn assemble(
    pages: Vec<WasmChapterPageContent>,
    access: Access<'_>,
) -> Result<ChapterParts, Failure> {
    let start = Instant::now();
    let (text, references) = plan(pages)?;
    let mut images = Vec::with_capacity(references.len());
    if references.is_empty() {
        return Ok(ChapterParts { text, images });
    }

    access.active()?;
    let (revision, mut context) = access.session(true)?;
    let origin = validate_public_https_url(access.chapter_key)
        .map_err(|_| Failure::Invalid)?
        .origin();
    let checked = Checked {
        access,
        revision,
        origin,
        deadline: start
            .checked_add(context.limits.deadline)
            .ok_or(Failure::Limit)?,
        wire: Mutex::new(Wire {
            calls: context.limits.max_requests,
            bytes: MAX_WIRE,
            failure: None,
        }),
    };
    let mut remaining = Remaining {
        bytes: MAX_STORED,
        pixels: MAX_PIXELS,
    };
    remaining.charge(text.len(), 0)?;
    for reference in &references {
        context
            .policy
            .validate_cached_response(&reference.url, "")
            .map_err(|_| Failure::Changed)?;
        remaining.charge(reference.alt.as_ref().map_or(0, String::len), 0)?;
    }

    let mut seen = BTreeMap::new();
    for reference in references {
        checked.remaining()?;
        let asset = match seen.entry(reference.url) {
            std::collections::btree_map::Entry::Occupied(entry) => entry.into_mut(),
            std::collections::btree_map::Entry::Vacant(entry) => {
                let raw = checked.fetch(&mut context, entry.key())?;
                let asset = Asset::decode(&raw, remaining.bytes, remaining.pixels)?;
                entry.insert(asset)
            }
        };
        // Account for every occurrence, even if a storage adapter serializes
        // the same allocation multiple times.
        remaining.charge(
            asset.png.len(),
            u64::from(asset.width) * u64::from(asset.height),
        )?;
        images.push(ChapterImage {
            sequence: reference.sequence,
            text_offset: reference.text_offset,
            alt: reference.alt,
            width: asset.width,
            height: asset.height,
            png: Arc::clone(&asset.png),
        });
    }
    checked.check(true)?;
    Ok(ChapterParts { text, images })
}

#[cfg(test)]
mod tests;
