//! One on-demand sheet per selected video. No disk cache, automatic retries,
//! remote URLs or provider metadata in the thumbnail returned to the player.
use super::{
    DENIED, EXPIRED, INVALID, LIMIT, UNSUPPORTED, VideoAsset, stream, validate_public_https_url,
};
use crate::data::cover::{self, ImageFailure};
use image::{RgbaImage, imageops};
use nextreader_source_host::{
    content::{Segment, Track},
    storyboard::{Sheet, for_track},
};
use reqwest::{
    StatusCode,
    header::{ACCEPT, ACCEPT_ENCODING, CONTENT_ENCODING, CONTENT_TYPE},
};
use std::{io::Read, sync::Mutex, time::Duration};

const NETWORK: &str = "video.network";
const MAX_SHEET: usize = 1024 * 1024;
const MAX_PIXELS: u32 = 512 * 1024;
const MAX_PNG: usize = 192 * 1024;

pub(super) struct Storyboard {
    sheet: Sheet,
    cache: Mutex<Option<Result<Atlas, String>>>,
}

pub(super) fn select(segment: &Segment, track: &Track) -> Option<Storyboard> {
    let sheet = for_track(segment, track)?;
    Some(Storyboard {
        sheet,
        cache: Mutex::new(None),
    })
}

struct Atlas {
    pixels: RgbaImage,
    width: u32,
    height: u32,
    last: Option<(u32, Vec<u8>)>,
}

fn image_error(error: ImageFailure) -> String {
    match error {
        ImageFailure::Input | ImageFailure::Limit => LIMIT,
        ImageFailure::Invalid => INVALID,
        ImageFailure::Unavailable => "video.unavailable",
    }
    .into()
}

impl Atlas {
    fn decode(bytes: &[u8], sheet: &Sheet) -> Result<Self, String> {
        cover::with_raster(bytes, false, |image| {
            if image.width() % sheet.columns != 0 || image.height() % sheet.rows != 0 {
                return Err(ImageFailure::Invalid);
            }
            let w = image.width() / sheet.columns;
            let h = image.height() / sheet.rows;
            let pixels = f64::from(image.width()) * f64::from(image.height());
            let scale = (f64::from(MAX_PIXELS) / pixels)
                .sqrt()
                .min(240.0 / f64::from(w))
                .min(135.0 / f64::from(h))
                .min(1.0);
            let width = ((f64::from(w) * scale) as u32).max(1);
            let height = ((f64::from(h) * scale) as u32).max(1);
            let wide = width * sheet.columns;
            let high = height * sheet.rows;
            if wide * high > MAX_PIXELS {
                return Err(ImageFailure::Limit);
            }
            let reduced = if (wide, high) == (image.width(), image.height()) {
                image
            } else {
                image.thumbnail_exact(wide, high)
            };
            Ok(Self {
                pixels: reduced.into_rgba8(),
                width,
                height,
                last: None,
            })
        })
        .map_err(image_error)
    }

    fn frame(&mut self, sheet: &Sheet, position_ms: u32) -> Result<Vec<u8>, String> {
        let frame = (position_ms / sheet.interval_ms).min(sheet.frames - 1);
        if let Some((number, bytes)) = &self.last
            && *number == frame
        {
            return Ok(bytes.clone());
        }
        let x = (frame % sheet.columns) * self.width;
        let y = (frame / sheet.columns) * self.height;
        let tile = imageops::crop_imm(&self.pixels, x, y, self.width, self.height).to_image();
        let png = cover::bounded_png(tile, MAX_PNG).map_err(image_error)?;
        self.last = Some((frame, png.clone()));
        Ok(png)
    }
}

impl VideoAsset {
    fn preview_source(&self) -> Result<&Storyboard, String> {
        let board = self.storyboard.as_ref().ok_or(UNSUPPORTED)?;
        if self.quality.live
            || self.quality.audio_only
            || self.quality.deferred
            || (board.sheet.frames > 1 && !self.quality.seekable)
        {
            return Err(DENIED.into());
        }
        if !board.sheet.current() {
            return Err(EXPIRED.into());
        }
        Ok(board)
    }

    pub(crate) fn preview_interval_ms(&self) -> Option<u32> {
        let sheet = &self.preview_source().ok()?.sheet;
        Some(if sheet.frames == 1 {
            u32::MAX
        } else {
            sheet.interval_ms
        })
    }

    pub(crate) fn preview(&self, position_ms: u32) -> Result<Vec<u8>, String> {
        self.check()?;
        let board = self.preview_source()?;
        let mut slot = board.cache.try_lock().map_err(|_| "video.busy")?;
        // A failed fetch is terminal for this selection. Dragging a slider
        // across a missing or invalid sheet cannot repeatedly hit a provider.
        let atlas = slot
            .get_or_insert_with(|| self.load_atlas(&board.sheet))
            .as_mut()
            .map_err(|error| error.clone())?;
        let bytes = atlas.frame(&board.sheet, position_ms)?;
        self.check()?;
        self.preview_source()?;
        Ok(bytes)
    }

    fn load_atlas(&self, sheet: &Sheet) -> Result<Atlas, String> {
        let selected = validate_public_https_url(&self.choice.url).map_err(|_| DENIED)?;
        if selected.origin() != sheet.url.origin() {
            return Err(DENIED.into());
        }
        self.policy()
            .validate_cached_response(sheet.url.as_str(), "")
            .map_err(|_| DENIED)?;
        let response = stream::client()?
            .get(sheet.url.clone())
            .header(ACCEPT, "image/jpeg, image/png")
            .header(ACCEPT_ENCODING, "identity")
            .timeout(Duration::from_secs(8))
            .send()
            .map_err(|_| NETWORK)?;
        match response.status() {
            StatusCode::OK => (),
            StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN | StatusCode::GONE => {
                return Err(EXPIRED.into());
            }
            status if status.is_redirection() => return Err(DENIED.into()),
            _ => return Err(NETWORK.into()),
        }
        let headers = response.headers();
        let mime = headers
            .get(CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.split(';').next())
            .ok_or(INVALID)?
            .trim()
            .to_ascii_lowercase();
        if !matches!(mime.as_str(), "image/png" | "image/jpeg")
            || headers.get_all(CONTENT_TYPE).iter().count() != 1
            || headers
                .get_all(CONTENT_ENCODING)
                .iter()
                .any(|v| !v.as_bytes().eq_ignore_ascii_case(b"identity"))
        {
            return Err(UNSUPPORTED.into());
        }
        let size = response.content_length();
        if size.is_some_and(|n| n == 0 || n > MAX_SHEET as u64) {
            return Err(LIMIT.into());
        }
        let mut bytes = Vec::with_capacity(size.unwrap_or_default() as usize);
        response
            .take(MAX_SHEET as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| NETWORK)?;
        if bytes.len() > MAX_SHEET {
            return Err(LIMIT.into());
        }
        if size.is_some_and(|n| n != bytes.len() as u64)
            || cover::cover_media(&bytes).is_none_or(|(_, kind)| kind != mime)
        {
            return Err(INVALID.into());
        }
        self.check()?;
        self.preview_source()?;
        Atlas::decode(&bytes, sheet)
    }
}
