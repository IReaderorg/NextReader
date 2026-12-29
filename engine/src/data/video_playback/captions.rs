//! An open decoder ticket is the only way to select the original episode.
//! Additional subtitle providers need their own approval for each selection.
use super::{Asset, Player, VideoAsset, current};
use crate::data::wasm_sources::{
    attachments,
    jobs::{self, Job},
};
use crate::domain::{attachments::AttachmentCatalog, video::VideoCue};
use omnira_source_host::runtime::sha256_hex;

const STALE: &str = "video.stale";
const INVALID: &str = "video.invalid";

fn request_key(ticket: &str, operation: &str) -> Result<String, String> {
    if operation.is_empty()
        || operation.len() > 96
        || !operation
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'.' | b'-'))
    {
        return Err(INVALID.into());
    }
    Ok(sha256_hex(
        format!("caption/{ticket}/{operation}").as_bytes(),
    ))
}

fn scoped<T>(
    ticket: &str,
    operation: &str,
    run: impl FnOnce(&Player, &VideoAsset, &Job) -> Result<T, String>,
) -> Result<Option<T>, String> {
    let player = current(ticket)?;
    let Asset::Remote(asset) = &player.asset else {
        return Ok(None);
    };
    if asset.quality().live || asset.quality().replay {
        return Ok(None);
    }
    if !asset.still_allowed() {
        return Err(STALE.into());
    }
    let id = request_key(ticket, operation)?;
    let job = {
        let mut pending = player.caption_job.lock().map_err(|_| STALE)?;
        if !player.active() {
            return Err(STALE.into());
        }
        if pending.is_some() {
            return Err("video.busy".into());
        }
        let job = Job::start_scoped(id.clone())?;
        *pending = Some(id.clone());
        job
    };
    let response = run(&player, asset, &job);
    {
        let mut pending = player.caption_job.lock().map_err(|_| STALE)?;
        if pending.as_deref() != Some(id.as_str()) {
            return Err(STALE.into());
        }
        *pending = None;
    }
    job.current()?;
    if !player.active() || !asset.still_allowed() {
        return Err(STALE.into());
    }
    response.map(Some)
}

fn empty() -> AttachmentCatalog {
    AttachmentCatalog {
        items: Vec::new(),
        truncated: false,
    }
}

pub fn catalog(ticket: &str, operation: &str) -> Result<AttachmentCatalog, String> {
    Ok(scoped(ticket, operation, |player, asset, job| {
        // Both discovery paths read local metadata only. An unavailable
        // optional provider must not hide a different, usable track.
        let adaptive = player
            .adaptive
            .get()
            .map(|session| session.caption_tracks(asset))
            .transpose();
        let other = asset
            .caption_scope()
            .map(|(dir, scope)| attachments::captions(dir, scope, job))
            .transpose();
        let mut result = match other {
            Ok(rows) => rows.unwrap_or_else(empty),
            Err(_) if matches!(&adaptive, Ok(Some(rows)) if !rows.is_empty()) => {
                AttachmentCatalog {
                    truncated: true,
                    ..empty()
                }
            }
            Err(error) => return Err(error),
        };
        match adaptive {
            Ok(Some(mut tracks)) => {
                tracks.append(&mut result.items);
                result.truncated |= tracks.len() > 128;
                tracks.truncate(128);
                result.items = tracks;
            }
            Err(_) if !result.items.is_empty() => result.truncated = true,
            Err(error) => return Err(error),
            Ok(None) => {}
        }
        Ok(result)
    })?
    .unwrap_or_else(empty))
}

/// HTTP clients share the process registry. A ticket from another server
/// profile cannot authorize a search or retrieve a selected track.
pub fn check_caption_ticket(dir: &str, ticket: String) -> Result<String, String> {
    let player = current(&ticket)?;
    super::review_asset(dir, &player)?;
    Ok(ticket)
}

pub fn discover(
    ticket: &str,
    operation: &str,
    provider: &str,
    origins: Vec<String>,
    consent: bool,
) -> Result<AttachmentCatalog, String> {
    if !consent {
        return Err("video.permission".into());
    }
    scoped(ticket, operation, |_, asset, job| {
        let (dir, scope) = asset.caption_scope().ok_or(STALE)?;
        scope.discover(dir, provider, &origins, job)
    })?
    .ok_or_else(|| "video.unsupported".into())
}

pub fn read(
    ticket: &str,
    operation: &str,
    track: &str,
    origins: Vec<String>,
    consent: bool,
) -> Result<Vec<VideoCue>, String> {
    if !consent {
        return Err("video.permission".into());
    }
    scoped(ticket, operation, |player, asset, job| {
        if track.starts_with("hls.") {
            let session = player.adaptive.get().ok_or(STALE)?;
            return session.caption_cues(asset, track, &origins, &|| {
                player.active() && job.current().is_ok()
            });
        }
        let (dir, scope) = asset.caption_scope().ok_or(STALE)?;
        attachments::caption_cues(dir, scope, track, origins, job, consent)
    })?
    .ok_or_else(|| "video.unsupported".into())
}

pub fn cancel(ticket: &str, operation: &str) -> Result<(), String> {
    let Ok(player) = current(ticket) else {
        return Ok(());
    };
    let id = request_key(ticket, operation)?;
    let mut pending = player.caption_job.lock().map_err(|_| STALE)?;
    if pending.as_deref() == Some(id.as_str()) {
        *pending = None;
    }
    // A cancellation can arrive before the operation on the other transport.
    jobs::cancel_scoped(id)
}

pub(super) fn stop(player: &Player) {
    if let Ok(mut pending) = player.caption_job.lock()
        && let Some(id) = pending.take()
    {
        let _ = jobs::cancel_scoped(id);
    }
}
