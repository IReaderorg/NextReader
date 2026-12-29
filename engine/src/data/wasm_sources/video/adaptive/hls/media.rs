use super::super::{Build, Kind, MAX_SEGMENTS, Piece, Window};
use super::{
    Clock, INVALID, LIMIT, MAX_TRACKS, STALE, UNSUPPORTED, Url, hls_attributes, positive, transport,
};
use std::fmt::Write;

pub(super) struct Media {
    pub native: String,
    pub init: String,
    pub segments: Vec<Piece>,
    pub fragmented: bool,
    pub live: bool,
    pub refresh: u32,
    sequence: u64,
}

impl Media {
    /// Keep a rolling playlist on the same timeline without retaining the
    /// history of every segment. A late refresh must not rewind the player.
    pub fn align(&mut self, build: &Build<'_>, id: &str) -> Result<(), String> {
        let last = self
            .sequence
            .checked_add(self.segments.len() as u64 - 1)
            .ok_or(LIMIT)?;
        let mut clocks = build.session.clocks.lock().map_err(|_| STALE)?;
        let offset = match clocks.get(id) {
            Some(clock) if last < clock.sequence => return Err(STALE.into()),
            Some(clock) if clock.sequence >= self.sequence => {
                let i = (clock.sequence - self.sequence) as usize;
                clock
                    .start
                    .checked_sub(self.segments.get(i).ok_or(INVALID)?.start_ms)
                    .ok_or(STALE)?
            }
            Some(clock) => {
                // A backgrounded tab or an unselected quality can miss an
                // entire window. Keep elapsed time instead of replaying the
                // new tail immediately after the previous visible fragment.
                let gap = self.sequence - clock.sequence - 1;
                let step = self.segments.first().ok_or(INVALID)?.duration_ms;
                let skipped = gap.checked_mul(step).ok_or(LIMIT)?;
                clock.end.checked_add(skipped).ok_or(LIMIT)?
            }
            None if clocks.len() >= MAX_TRACKS => return Err(LIMIT.into()),
            None => 0,
        };
        for piece in &mut self.segments {
            piece.start_ms = piece.start_ms.checked_add(offset).ok_or(LIMIT)?;
            if piece.start_ms > 48 * 60 * 60 * 1000 {
                return Err(LIMIT.into());
            }
        }
        let tail = self.segments.last().ok_or(INVALID)?;
        clocks.insert(
            id.to_owned(),
            Clock {
                sequence: last,
                start: tail.start_ms,
                end: tail.start_ms.checked_add(tail.duration_ms).ok_or(LIMIT)?,
            },
        );
        Ok(())
    }
}

fn span(value: &str, previous: Option<u64>) -> Result<Window, String> {
    let (length, offset) = if let Some((length, start)) = value.split_once('@') {
        (length, start.parse::<u64>().map_err(|_| INVALID)?)
    } else {
        (value, previous.ok_or(INVALID)?)
    };
    Window::new(offset, length.parse::<u64>().map_err(|_| INVALID)?)
}

pub(super) fn duration(value: &str) -> Result<u64, String> {
    let seconds = value
        .split(',')
        .next()
        .ok_or(INVALID)?
        .parse::<f64>()
        .map_err(|_| INVALID)?;
    if !(0.001..=3600.0).contains(&seconds) {
        return Err(INVALID.into());
    }
    Ok((seconds * 1000.0).round() as u64)
}

pub(super) fn parse(
    build: &mut Build<'_>,
    base: &Url,
    text: &str,
    audio: bool,
) -> Result<Media, String> {
    let mut native = String::from("#EXTM3U\n#EXT-X-VERSION:7\n");
    let mut init = String::new();
    let mut segments = Vec::new();
    let mut target = None;
    let mut first = None;
    let mut pending = None;
    let mut byte_range = None;
    let mut prior: Option<(Url, u64)> = None;
    let mut fragmented = true;
    let mut encrypted = false;
    let mut ended = false;
    let mut start = 0u64;
    for line in text
        .lines()
        .skip(1)
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let (tag, value) = line.split_once(':').unwrap_or((line, ""));
        match tag {
            "#EXT-X-TARGETDURATION" => {
                let seconds = positive(value)?;
                if seconds > 3600 || target.replace(seconds).is_some() {
                    return Err(INVALID.into());
                }
                let _ = writeln!(native, "#EXT-X-TARGETDURATION:{seconds}");
            }
            "#EXT-X-MEDIA-SEQUENCE" => {
                let sequence = value.parse::<u64>().map_err(|_| INVALID)?;
                if !segments.is_empty() || first.replace(sequence).is_some() {
                    return Err(INVALID.into());
                }
                let _ = writeln!(native, "#EXT-X-MEDIA-SEQUENCE:{sequence}");
            }
            "#EXT-X-DISCONTINUITY-SEQUENCE" => {
                let sequence = value.parse::<u64>().map_err(|_| INVALID)?;
                let _ = writeln!(native, "#EXT-X-DISCONTINUITY-SEQUENCE:{sequence}");
            }
            "#EXT-X-DISCONTINUITY" | "#EXT-X-GAP" => {
                fragmented = false;
                let _ = writeln!(native, "{tag}");
            }
            "#EXT-X-INDEPENDENT-SEGMENTS" => native.push_str("#EXT-X-INDEPENDENT-SEGMENTS\n"),
            "#EXT-X-KEY" => {
                if pending.is_some() || ended {
                    return Err(INVALID.into());
                }
                match transport(value)? {
                    None => {
                        if encrypted {
                            native.push_str("#EXT-X-KEY:METHOD=NONE\n");
                        }
                        encrypted = false;
                    }
                    Some(key) => {
                        // Keep full-segment transport separate from byte ranges,
                        // initialization maps and the clear fMP4 decoder.
                        if !init.is_empty() {
                            return Err(UNSUPPORTED.into());
                        }
                        // A media/CDN grant cannot redirect transport identity.
                        let url = super::super::playlist_reference(base, key.reference)?;
                        if url == *base {
                            return Err(INVALID.into());
                        }
                        let resource = build.register(url, audio, Kind::Identity)?;
                        let _ = write!(native, "#EXT-X-KEY:METHOD=AES-128,URI=\"{resource}\"");
                        if let Some(iv) = key.iv {
                            let _ = write!(native, ",IV=0x{iv:0>32}");
                        }
                        native.push('\n');
                        encrypted = true;
                        fragmented = false;
                    }
                }
            }
            "#EXT-X-MAP" => {
                if encrypted {
                    return Err(UNSUPPORTED.into());
                }
                let fields = hls_attributes(value).map_err(|_| INVALID)?;
                let url = build.resolve(base, fields.get("URI").ok_or(INVALID)?)?;
                let range = fields
                    .get("BYTERANGE")
                    .map(|s| span(s, Some(0)))
                    .transpose()?;
                let next = build.register(url, audio, Kind::Fragment(range))?;
                if !init.is_empty() && init != next {
                    fragmented = false;
                }
                init = next;
                let _ = writeln!(native, "#EXT-X-MAP:URI=\"{init}\"");
            }
            "#EXT-X-BYTERANGE" => {
                if byte_range.replace(value).is_some() {
                    return Err(INVALID.into());
                }
            }
            "#EXTINF" => {
                if ended || pending.replace(duration(value)?).is_some() {
                    return Err(INVALID.into());
                }
            }
            "#EXT-X-ENDLIST" => {
                if pending.is_some() || ended {
                    return Err(INVALID.into());
                }
                ended = true;
                native.push_str("#EXT-X-ENDLIST\n");
            }
            _ if line.starts_with('#') => {}
            _ => {
                if segments.len() >= MAX_SEGMENTS {
                    return Err(LIMIT.into());
                }
                let ms = pending.take().ok_or(INVALID)?;
                let url = build.resolve(base, line)?;
                if url == *base {
                    return Err(INVALID.into());
                }
                let previous = prior
                    .as_ref()
                    .filter(|(u, _)| u == &url)
                    .map(|(_, end)| *end);
                let range = byte_range.take().map(|s| span(s, previous)).transpose()?;
                prior = range.map(|w| (url.clone(), w.offset + w.length));
                if init.is_empty() {
                    fragmented = false;
                }
                let kind = if encrypted {
                    if range.is_some() {
                        return Err(UNSUPPORTED.into());
                    }
                    Kind::Transport
                } else {
                    Kind::Fragment(range)
                };
                let local = build.register(url, audio, kind)?;
                let number = first
                    .unwrap_or(0)
                    .checked_add(segments.len() as u64)
                    .ok_or(LIMIT)?;
                let _ = writeln!(native, "#EXTINF:{}.{:03},\n{local}", ms / 1000, ms % 1000);
                segments.push(Piece {
                    id: number.to_string(),
                    url: local,
                    start_ms: start,
                    duration_ms: ms,
                });
                start = start.checked_add(ms).ok_or(LIMIT)?;
            }
        }
    }
    if pending.is_some() || byte_range.is_some() || segments.is_empty() {
        return Err(INVALID.into());
    }
    Ok(Media {
        native,
        init,
        segments,
        fragmented,
        live: !ended,
        refresh: target.ok_or(INVALID)?.saturating_mul(500),
        sequence: first.unwrap_or(0),
    })
}
