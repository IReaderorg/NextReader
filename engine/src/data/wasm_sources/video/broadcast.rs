//! A guide row may be visible before or after its playback window. Selection
//! and resolution must still agree on programme identity and the active phase.
use super::{EXPIRED, INVALID, sha256_hex};
use crate::domain::video::{VideoBroadcast, VideoQuality};
use nextreader_source_host::{
    broadcast::{Programme, programme},
    content::{Part, Track, Work},
};
use nextreader_source_sdk::media::VideoChoice;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Clone, Copy, PartialEq, Eq, serde::Serialize)]
enum Phase {
    Upcoming,
    Live,
    Replay,
    Unavailable,
    Ended,
}

fn now() -> Result<u64, String> {
    Ok(SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(|_| EXPIRED)?
        .as_secs())
}

fn phase(row: &Programme, time: u64) -> Phase {
    if row.starts_at.is_some_and(|start| time < start) {
        Phase::Upcoming
    } else if row.ends_at.is_some_and(|end| time >= end) {
        if row.replay_until.is_some_and(|end| time < end) {
            Phase::Replay
        } else {
            Phase::Ended
        }
    } else if row.live_allowed {
        Phase::Live
    } else {
        Phase::Unavailable
    }
}

#[derive(serde::Serialize)]
pub(super) struct Guide {
    row: Programme,
    phase: Phase,
}

impl Guide {
    pub fn read(work: &Work, part: &Part) -> Result<Option<Self>, String> {
        let Some(row) = programme(work, part)? else {
            return Ok(None);
        };
        Ok(Some(Self {
            phase: phase(&row, now()?),
            row,
        }))
    }

    pub fn playable(&self) -> bool {
        matches!(self.phase, Phase::Live | Phase::Replay)
    }

    pub fn restrict(&self, quality: &mut VideoQuality) -> Result<(), String> {
        if !self.playable() || self.phase != phase(&self.row, now()?) {
            return Err(EXPIRED.into());
        }
        quality.live = self.phase == Phase::Live;
        quality.replay = self.phase == Phase::Replay;
        quality.seekable &= self.row.seek_allowed;
        // A replay window cannot authorize an indefinite offline copy.
        quality.download_allowed = false;
        let deadline = if quality.live {
            self.row.ends_at
        } else {
            self.row.replay_until
        };
        quality.expires_at = quality
            .expires_at
            .into_iter()
            .chain(deadline.map(|n| n as i64))
            .min();
        valid(quality)
    }

    pub fn public(self) -> VideoBroadcast {
        VideoBroadcast {
            kind: self.row.kind,
            channel: self.row.channel,
            starts_at: self.row.starts_at.map(|n| n as i64),
            ends_at: self.row.ends_at.map(|n| n as i64),
            replay_until: self.row.replay_until.map(|n| n as i64),
            live_allowed: self.row.live_allowed,
            seek_allowed: self.row.seek_allowed,
            state: match self.phase {
                Phase::Upcoming => "upcoming",
                Phase::Live => "live",
                Phase::Replay => "replay",
                Phase::Unavailable => "unavailable",
                Phase::Ended => "ended",
            }
            .to_owned(),
        }
    }
}

pub(super) fn same(reviewed: Option<&Guide>, resolved: Option<&Guide>) -> bool {
    match (reviewed, resolved) {
        (None, None) => true,
        (Some(a), Some(b)) => {
            a.playable()
                && b.playable()
                && a.phase == b.phase
                && a.row.kind == b.row.kind
                && a.row.channel == b.row.channel
                && a.row.starts_at == b.row.starts_at
                && a.row.ends_at == b.row.ends_at
        }
        _ => false,
    }
}

/// Preserve non-broadcast identities. A change to the guide, current phase
/// or transport rights invalidates earlier programme and extractor choices.
pub(super) fn selection(
    binding: &impl serde::Serialize,
    guide: Option<&Guide>,
    track: &Track,
) -> Result<String, String> {
    let encoded = match guide {
        Some(guide) => serde_json::to_vec(&(
            "broadcast/v1",
            binding,
            guide,
            track.seekable,
            track.cast,
            track.adaptive,
        )),
        None => serde_json::to_vec(binding),
    }
    .map_err(|_| INVALID)?;
    Ok(sha256_hex(&encoded))
}

pub(super) fn valid(quality: &VideoQuality) -> Result<(), String> {
    if let Some(expiry) = quality.expires_at
        && expiry <= now()? as i64
    {
        return Err(EXPIRED.into());
    }
    Ok(())
}

pub(super) fn apply(choice: &mut VideoChoice, quality: &VideoQuality) -> Result<(), String> {
    valid(quality)?;
    // The transport uses this private deadline, including subtitle requests.
    choice.expires_at = quality.expires_at.map(|t| t as u64);
    Ok(())
}
