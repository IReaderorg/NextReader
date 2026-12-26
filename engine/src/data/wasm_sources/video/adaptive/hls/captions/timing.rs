//! RFC 8216 section 3.5. WebVTT cues use full display intervals, even when
//! the same cue appears in multiple consecutive segments.
use super::{INVALID, LIMIT, MAX_OUTPUT, MAX_TIME_MS, UNSUPPORTED, VideoCue};
use crate::domain::video::subtitles;
use std::collections::HashSet;

const PTS_WRAP: i64 = 1 << 33;
const TICKS_PER_MS: i64 = 90;
const MAX_CUES: usize = 6_000;

#[derive(Clone, Copy, Default)]
pub(super) struct Mapping {
    offset_ticks: Option<i64>,
}

impl Mapping {
    fn parse(value: &str) -> Result<Self, String> {
        let mut local = None;
        let mut mpeg = None;
        for field in value.split(',') {
            let (key, value) = field.trim().split_once(':').ok_or(INVALID)?;
            match key {
                "LOCAL" if local.is_none() => {
                    local = Some(i64::from(
                        subtitles::timestamp(value, true).map_err(|_| INVALID)?,
                    ));
                }
                "MPEGTS" if mpeg.is_none() && value.bytes().all(|b| b.is_ascii_digit()) => {
                    mpeg = Some(
                        value
                            .parse::<i64>()
                            .ok()
                            .filter(|n| *n < PTS_WRAP)
                            .ok_or(INVALID)?,
                    );
                }
                _ => return Err(INVALID.into()),
            }
        }
        let offset = mpeg.ok_or(INVALID)? - local.ok_or(INVALID)? * TICKS_PER_MS;
        Ok(Self {
            offset_ticks: Some(offset),
        })
    }

    fn align(self, cue: &mut VideoCue, start_ms: u64, end_ms: u64) -> Result<(), String> {
        let duration = i64::from(cue.end_ms) - i64::from(cue.start_ms);
        let mut start = i64::from(cue.start_ms);
        if let Some(offset) = self.offset_ticks {
            // Use the nearest 33-bit PTS epoch for this segment. An unmapped
            // WebVTT timestamp already uses the presentation's origin.
            let pts = start * TICKS_PER_MS + offset;
            let expected = start_ms as i64 * TICKS_PER_MS;
            let wraps = (expected - pts + PTS_WRAP / 2).div_euclid(PTS_WRAP);
            start = (pts + wraps * PTS_WRAP + TICKS_PER_MS / 2).div_euclid(TICKS_PER_MS);
        }
        let end = start + duration;
        // A small tolerance covers EXTINF rounding. Reject unsupported time
        // bases instead of guessing that a local clock restarts at each file.
        if end <= 0
            || end > MAX_TIME_MS as i64
            || end + 150 <= start_ms as i64
            || start >= end_ms as i64 + 150
        {
            return Err(UNSUPPORTED.into());
        }
        cue.start_ms = start.max(0) as u32;
        cue.end_ms = end as u32;
        Ok(())
    }
}

fn header(raw: &str) -> Result<(Mapping, bool), String> {
    let mut lines = raw.trim_start_matches('\u{feff}').lines().map(str::trim);
    let line = lines.next().ok_or(INVALID)?;
    if line.contains("-->")
        || !line
            .strip_prefix("WEBVTT")
            .is_some_and(|s| s.is_empty() || s.starts_with([' ', '\t']))
    {
        return Err(INVALID.into());
    }
    let mut map = None;
    for line in lines.by_ref().take_while(|line| !line.is_empty()) {
        if line.len() > 8192 || line.contains("-->") {
            return Err(INVALID.into());
        }
        if line.starts_with("X-TIMESTAMP-MAP") {
            let value = line.strip_prefix("X-TIMESTAMP-MAP=").ok_or(INVALID)?;
            if map.replace(Mapping::parse(value)?).is_some() {
                return Err(INVALID.into());
            }
        }
    }
    Ok((map.unwrap_or_default(), lines.any(|line| !line.is_empty())))
}

pub(super) fn initialization(raw: &str) -> Result<Mapping, String> {
    let (mapping, has_cues) = header(raw)?;
    if has_cues {
        return Err(UNSUPPORTED.into());
    }
    Ok(mapping)
}

#[derive(Default)]
pub(super) struct Timeline {
    cues: Vec<VideoCue>,
    seen: HashSet<(u32, u32, String)>,
    bytes: usize,
}

impl Timeline {
    pub fn append(
        &mut self,
        raw: &str,
        init: Option<Mapping>,
        start_ms: u64,
        end_ms: u64,
    ) -> Result<(), String> {
        let with_header;
        let (mapping, input) = match init {
            Some(mapping) => {
                let body = raw.trim_start_matches('\u{feff}').trim_start();
                if body.is_empty() {
                    return Ok(());
                }
                if body.starts_with("WEBVTT") || body.starts_with("X-TIMESTAMP-MAP") {
                    return Err(UNSUPPORTED.into());
                }
                with_header = format!("WEBVTT\n\n{body}");
                (mapping, with_header.as_str())
            }
            None => {
                let (mapping, has_cues) = header(raw)?;
                if !has_cues {
                    return Ok(());
                }
                (mapping, raw)
            }
        };
        let cues = subtitles::parse(input.as_bytes()).map_err(|error| {
            if error == "video.limit" {
                LIMIT
            } else {
                INVALID
            }
        })?;
        let mut encoded = Vec::new();
        for mut cue in cues {
            if cue.text.contains("://") || cue.text.trim_start().starts_with("//") {
                return Err(INVALID.into());
            }
            mapping.align(&mut cue, start_ms, end_ms)?;
            if !self
                .seen
                .insert((cue.start_ms, cue.end_ms, cue.text.clone()))
            {
                continue;
            }
            encoded.clear();
            serde_json::to_writer(&mut encoded, &cue).map_err(|_| INVALID)?;
            self.bytes += encoded.len() + 1;
            if self.cues.len() >= MAX_CUES || self.bytes >= MAX_OUTPUT {
                return Err(LIMIT.into());
            }
            self.cues.push(cue);
        }
        Ok(())
    }

    pub fn finish(mut self) -> Result<Vec<VideoCue>, String> {
        if self.cues.is_empty() {
            return Err(UNSUPPORTED.into());
        }
        self.cues.sort_by_key(|cue| cue.start_ms);
        Ok(self.cues)
    }
}
