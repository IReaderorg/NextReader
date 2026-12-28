//! Only clear fragmented MP4 enters the browser index. Reject a failed
//! explicit selection. Only initial discovery may omit a broken mirror.
use super::{
    Build, DENIED, INVALID, LIMIT, MAX_FILES, MAX_TRACKS, Output, Rendition, STALE, Track,
    UNSUPPORTED, index, inspect, media, mse_info,
};
use std::{collections::HashSet, time::Instant};

pub(super) fn skippable(error: &str, selected: bool) -> bool {
    !selected && matches!(error, INVALID | UNSUPPORTED | "video.network")
}

// A partial refresh is an exact set of local choices. Do not request
// even a valid child when another ID disappeared from the current master.
pub(super) fn requested(
    rows: &[Rendition],
    selection: Option<&str>,
) -> Result<[bool; MAX_TRACKS], String> {
    let Some(ids) = selection else {
        return Ok([true; MAX_TRACKS]);
    };
    let mut slots = [false; MAX_TRACKS];
    for id in ids.split(',') {
        let row = rows.iter().find(|r| r.id() == id).ok_or(STALE)?;
        if slots[row.slot] {
            return Err(STALE.into());
        }
        slots[row.slot] = true;
    }
    if compatible(rows, &slots) != slots {
        return Err(STALE.into());
    }
    Ok(slots)
}

fn playlist(
    build: &mut Build<'_>,
    row: &Rendition,
    master: bool,
    text: &str,
) -> Result<media::Media, String> {
    let mut media = if master {
        let (effective, nested) = build.load(&row.url)?;
        if inspect(&nested, false)? {
            return Err(UNSUPPORTED.into());
        }
        media::parse(build, &effective, &nested, row.audio)?
    } else {
        media::parse(build, &row.url, text, row.audio)?
    };
    if media.live && !build.asset.quality.live {
        return Err(DENIED.into());
    }
    if !media.fragmented {
        return Err(UNSUPPORTED.into());
    }
    // No native decoder receives this copy.
    media.native = String::new();
    Ok(media)
}

// The MP4 index has one audio lane. Preserve the largest complete set of
// switchable video variants sharing a soundtrack, then the most audio
// options. Keep manifest order on ties. A failed audio group cannot
// leave silent or mismatched pictures.
pub(super) fn compatible(rows: &[Rendition], ready: &[bool; MAX_TRACKS]) -> [bool; MAX_TRACKS] {
    let mut score = (0, 0);
    let mut best = None;
    for row in rows
        .iter()
        .filter(|row| !row.alternative && ready[row.slot])
    {
        let voices = rows
            .iter()
            .filter(|r| r.alternative && ready[r.slot] && r.group == row.group)
            .count();
        if row.group.is_some() && row.embedded.is_none() && voices == 0 {
            continue;
        }
        let size = rows
            .iter()
            .filter(|r| !r.alternative && ready[r.slot] && r.group == row.group)
            .count();
        if (size, voices) > score {
            score = (size, voices);
            best = Some(&row.group);
        }
    }
    let mut keep = [false; MAX_TRACKS];
    for row in rows {
        keep[row.slot] = ready[row.slot] && best == Some(&row.group);
    }
    keep
}

// The player already displays resolution. Distinguish equal-height options
// and identical-rate mirrors without exposing a URI or a remote label.
pub(super) fn quality(row: &Rendition, choices: &[Rendition]) -> Option<String> {
    if row.audio {
        return None;
    }
    let rate = row.info.bandwidth? / 1000;
    let twin = choices.iter().any(|other| {
        !other.audio
            && other.slot != row.slot
            && other.info.height == row.info.height
            && other.info.bandwidth.map(|b| b / 1000) == Some(rate)
    });
    Some(if twin {
        format!("{rate} kbps ({})", row.slot + 1)
    } else {
        format!("{rate} kbps")
    })
}

// A child can fail after registering an init or a fragment. Never issue
// those capabilities. A shared fragment still belongs to its good sibling.
pub(super) fn paths<'a>(ticket: &str, tracks: &'a [Track]) -> HashSet<&'a str> {
    tracks
        .iter()
        .flat_map(|track| {
            std::iter::once(&track.init).chain(track.segments.iter().map(|piece| &piece.url))
        })
        .filter_map(|url| url.strip_prefix(ticket))
        .collect()
}

pub(super) fn render(
    build: &mut Build<'_>,
    choices: &mut Vec<Rendition>,
    master: bool,
    text: &str,
    audio: bool,
    selection: Option<&str>,
) -> Result<Output, String> {
    let requested = requested(choices, selection)?;
    let mut loaded: [Option<media::Media>; MAX_TRACKS] = std::array::from_fn(|_| None);
    let mut ready = [false; MAX_TRACKS];
    let mut failure = None;
    let mut total = 0;
    // Do not request soundtracks for pictures that already failed.
    choices.sort_by_key(|r| (r.alternative, !r.primary, !r.automatic));
    for row in choices.iter() {
        if !requested[row.slot] {
            continue;
        }
        if row.alternative
            && !choices
                .iter()
                .any(|r| !r.alternative && ready[r.slot] && r.group == row.group)
        {
            continue;
        }
        let media = match playlist(build, row, master, text) {
            Ok(media) => media,
            Err(error) if master && skippable(&error, selection.is_some()) => {
                if !(build.active)() {
                    return Err(STALE.into());
                }
                build.asset.check()?;
                if Instant::now() >= build.deadline {
                    return Err("video.network".into());
                }
                failure.get_or_insert(error);
                continue;
            }
            Err(error) => return Err(error),
        };
        total += media.segments.len() + 1;
        if total > MAX_FILES {
            return Err(LIMIT.into());
        }
        ready[row.slot] = true;
        loaded[row.slot] = Some(media);
    }
    let keep = compatible(choices, &ready);
    let kept = keep.iter().filter(|&&included| included).count();
    if selection.is_some_and(|ids| ids.split(',').count() != kept) {
        return Err(STALE.into());
    }
    if kept == 0 {
        return Err(failure.unwrap_or_else(|| UNSUPPORTED.into()));
    }
    let mut tracks = Vec::new();
    let mut live = false;
    let mut refresh = 30_000;
    for row in choices.iter().filter(|row| keep[row.slot]) {
        let mut media = loaded[row.slot].take().ok_or(INVALID)?;
        let id = row.id();
        if media.live {
            live = true;
            refresh = refresh.min(media.refresh);
        }
        // Keep the offset on the final sliding update carrying ENDLIST.
        if build.asset.quality.live {
            media.align(build, &id)?;
        }
        let mut track = Track::new(
            id,
            row.audio,
            mse_info(row, choices.iter().filter(|r| keep[r.slot])),
            media.init,
            media.segments,
        )?;
        if let Some(label) = quality(row, choices) {
            track.label = label;
        }
        tracks.push(track);
    }
    if !audio && !tracks.iter().any(|t| t.kind == "video") {
        return Err(UNSUPPORTED.into());
    }
    if kept < choices.len() {
        let allowed = paths(&build.session.ticket, &tracks);
        build
            .files
            .retain(|path, _| allowed.contains(path.as_str()));
        build.bytes = build
            .files
            .values()
            .map(|file| file.url.as_str().len())
            .sum();
        choices.retain(|row| keep[row.slot]);
    }
    index(tracks, live, refresh, live, build.asset.quality.seekable)
}
