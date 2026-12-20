//! Resolve only visible, manifest-declared raster occurrences in the archive.
//! A repeated reference shares its decoded asset and still spends every limit.
use super::{Archive, cover_media, resolve};
use crate::data::{
    backup::{MAX_ARCHIVE_IMAGES, MAX_ARCHIVE_PIXELS},
    wasm_sources::parts::{self, Asset, ChapterImage, MAX_ALT, MAX_IMAGES, MAX_PIXELS, MAX_STORED},
};
use nextreader_source_host::http::DEFAULT_MAX_COVER_BYTES;
use scraper::ElementRef;
use std::collections::{BTreeMap, HashMap};

pub(super) const INVALID: &str = "Invalid EPUB illustration";
const LIMIT: &str = "EPUB illustration limit exceeded";
type Occurrence = (ChapterImage, [u8; 32]);
pub(in crate::data) type ImportedPages = BTreeMap<u32, Vec<Occurrence>>;

pub(super) struct Reference {
    pub path: String,
    pub offset: usize,
    alt: Option<String>,
}

impl Reference {
    pub(super) fn collect(
        refs: &mut Vec<Self>,
        tag: ElementRef<'_>,
        offset: usize,
    ) -> Result<(), String> {
        let src = tag.attr("src").ok_or(INVALID)?;
        let alt = tag.attr("alt").unwrap_or_default();
        if refs.len() >= MAX_IMAGES || src.len() > 4096 || alt.len() > MAX_ALT {
            return Err(LIMIT.into());
        }
        if src.is_empty()
            || src.chars().any(char::is_control)
            || alt
                .chars()
                .any(|c| c.is_control() && !matches!(c, '\r' | '\n' | '\t'))
            || tag.attr("xml:base").is_some()
            || tag
                .ancestors()
                .filter_map(ElementRef::wrap)
                .any(|t| t.attr("xml:base").is_some())
        {
            return Err(INVALID.into());
        }
        refs.push(Self {
            path: src.to_owned(),
            offset,
            alt: (!alt.trim().is_empty() && !alt.contains("://")).then(|| alt.to_owned()),
        });
        Ok(())
    }
}

struct Checked {
    raw_len: usize,
    asset: Asset,
    pixels_id: [u8; 32],
}

struct Member {
    mime: Option<&'static str>,
    cached: Option<Checked>,
}

pub(super) struct Resources {
    members: HashMap<usize, Member>,
    count: usize,
    pixels: u64,
}

impl Resources {
    /// Index by ZIP member number. Many short references next to a deeply
    /// nested OPF must not allocate a copy of that entire path per item.
    pub(super) fn new(
        archive: &Archive<'_>,
        package: &str,
        manifest: roxmltree::Node<'_, '_>,
    ) -> Self {
        let mut members: HashMap<usize, Member> = HashMap::new();
        let has_base = |node: roxmltree::Node<'_, '_>| {
            node.attribute(("http://www.w3.org/XML/1998/namespace", "base"))
                .is_some()
        };
        let inherited_base = manifest.ancestors().any(has_base);
        for item in manifest.children().filter(|n| n.has_tag_name("item")) {
            let Some(name) = item
                .attribute("href")
                .and_then(|s| resolve(package, s).ok())
            else {
                continue;
            };
            let Some(index) = archive.zip.index_for_name(&name) else {
                continue;
            };
            let mime = match item.attribute("media-type") {
                _ if inherited_base
                    || has_base(item)
                    || item.attribute("id").is_none_or(str::is_empty) =>
                {
                    None
                }
                Some(s) if s.eq_ignore_ascii_case("image/png") => Some("image/png"),
                Some(s) if s.eq_ignore_ascii_case("image/jpeg") => Some("image/jpeg"),
                _ => None,
            };
            // Ambiguous aliases, missing IDs and unsupported declarations
            // cannot authorize that member as a required inline image.
            members
                .entry(index)
                .and_modify(|member| member.mime = None)
                .or_insert(Member { mime, cached: None });
        }
        Self {
            members,
            count: MAX_ARCHIVE_IMAGES,
            pixels: MAX_ARCHIVE_PIXELS,
        }
    }

    pub(super) fn chapter(
        &mut self,
        archive: &mut Archive<'_>,
        text: &str,
        refs: Vec<Reference>,
    ) -> Result<Vec<Occurrence>, String> {
        if !text.is_empty() {
            crate::domain::linked::validate_text(text).map_err(|_| INVALID)?;
        }
        self.count = self.count.checked_sub(refs.len()).ok_or(LIMIT)?;
        let mut raw = MAX_STORED.checked_sub(text.len()).ok_or(LIMIT)?;
        let mut stored = raw;
        let mut pixels = MAX_PIXELS;
        let mut pages = Vec::with_capacity(refs.len());
        for reference in refs {
            let member = archive
                .zip
                .index_for_name(&reference.path)
                .and_then(|i| self.members.get_mut(&i))
                .ok_or(INVALID)?;
            let mime = member.mime.ok_or(INVALID)?;
            let alt = reference.alt.as_ref().map_or(0, String::len);
            raw = raw.checked_sub(alt).ok_or(LIMIT)?;
            stored = stored.checked_sub(alt).ok_or(LIMIT)?;
            if let Some(checked) = &member.cached {
                archive.remaining = archive
                    .remaining
                    .checked_sub(checked.raw_len)
                    .ok_or(LIMIT)?;
            } else {
                let bytes = archive.read(&reference.path, raw.min(DEFAULT_MAX_COVER_BYTES))?;
                if cover_media(&bytes).map(|(_, kind)| kind) != Some(mime) {
                    return Err(INVALID.into());
                }
                let (asset, pixels_id) = Asset::decode_local(
                    &bytes,
                    stored.min(archive.remaining + bytes.len()),
                    pixels.min(self.pixels),
                )
                .map_err(|error| {
                    if error == parts::Failure::Limit {
                        LIMIT
                    } else {
                        INVALID
                    }
                })?;
                member.cached = Some(Checked {
                    raw_len: bytes.len(),
                    asset,
                    pixels_id,
                });
            }
            let checked = member.cached.as_ref().ok_or(INVALID)?;
            let asset = &checked.asset;
            let cost = u64::from(asset.width) * u64::from(asset.height);
            pixels = pixels.checked_sub(cost).ok_or(LIMIT)?;
            self.pixels = self.pixels.checked_sub(cost).ok_or(LIMIT)?;
            raw = raw.checked_sub(checked.raw_len).ok_or(LIMIT)?;
            stored = stored.checked_sub(asset.png.len()).ok_or(LIMIT)?;
            archive.remaining = archive
                .remaining
                .checked_sub(asset.png.len().saturating_sub(checked.raw_len))
                .ok_or(LIMIT)?;
            pages.push((
                ChapterImage {
                    sequence: pages.len() as u32,
                    text_offset: reference.offset as u32,
                    alt: reference.alt,
                    width: asset.width,
                    height: asset.height,
                    png: asset.png.clone(),
                },
                checked.pixels_id,
            ));
        }
        Ok(pages)
    }
}
