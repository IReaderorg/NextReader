//! A destination never gets the reader ticket, account state or upstream URL.
//! A second capability is valid only for the chosen peer and parent player.
use super::{Asset, Player, UNAVAILABLE, current, start_listener};
use crate::data::wasm_sources::video::VideoStream;
use std::{
    collections::HashMap,
    net::Ipv4Addr,
    sync::{
        Arc, LazyLock, Mutex, Weak,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};

mod renderer;
use renderer::Renderer;

const PERMISSION: &str = "video.permission";
const INVALID: &str = "video.invalid";
const EXPIRED: &str = "video.expired";
const BUSY: &str = "video.busy";
const UNSUPPORTED: &str = "video.unsupported";
const NETWORK: &str = "video.network";
const LIMIT: &str = "video.limit";
const EXTERNAL: Duration = Duration::from_secs(15 * 60);
const CAST: Duration = Duration::from_secs(2 * 60 * 60);
const CLAIM: Duration = Duration::from_secs(60);
const MAX_ACTIVE: usize = 2;
const MAX_MS: u32 = 100 * 60 * 60 * 1000 - 1;

static OUTPUTS: LazyLock<Mutex<HashMap<String, Weak<Player>>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));
static SETUP: Mutex<()> = Mutex::new(());

pub(super) struct Scope {
    owner: Weak<Player>,
    pub(super) peer: Ipv4Addr,
    renderer: Option<Renderer>,
    commands: Mutex<()>,
    selected: AtomicBool,
    finished: AtomicBool,
}

fn media_uri(player: &Player) -> String {
    format!("http://{}{}/video", player.host, player.path)
}

impl Scope {
    pub(super) fn active(&self, player: &Player) -> bool {
        let age = player.created.elapsed();
        let limit = if self.renderer.is_some() {
            CAST
        } else {
            EXTERNAL
        };
        age < limit
            && (age < CLAIM || player.used.load(Ordering::Acquire))
            && self.owner.upgrade().is_some_and(|owner| owner.active())
    }

    fn allowed(&self, player: &Player) -> Result<(), String> {
        if !player.active() || self.finished.load(Ordering::Acquire) {
            return Err(EXPIRED.into());
        }
        if !matches!(&player.asset, Asset::Remote(asset) if asset.destination_allowed()) {
            return Err(PERMISSION.into());
        }
        Ok(())
    }

    fn play(&self, player: &Player, position_ms: u32) -> Result<(), String> {
        let renderer = self.renderer.as_ref().ok_or(UNSUPPORTED)?;
        let _lock = self.commands.lock().map_err(|_| UNAVAILABLE)?;
        self.allowed(player)?;
        let uri = media_uri(player);
        renderer.select(&uri)?;
        self.selected.store(true, Ordering::Release);
        self.allowed(player)?;
        renderer.ensure_selected(&uri)?;
        self.allowed(player)?;
        renderer.play()?;
        if position_ms != 0 {
            self.allowed(player)?;
            renderer.ensure_selected(&uri)?;
            self.allowed(player)?;
            renderer.seek(position_ms)?;
        }
        self.allowed(player)
    }

    pub(super) fn stop(&self, player: &Player) -> Result<(), String> {
        player.stopped.store(true, Ordering::Release);
        let Some(renderer) = &self.renderer else {
            return Ok(());
        };
        let _lock = self.commands.lock().map_err(|_| UNAVAILABLE)?;
        if self.finished.swap(true, Ordering::AcqRel) || !self.selected.load(Ordering::Acquire) {
            return Ok(());
        }
        // A user may already have started a different movie on this device.
        // Never stop the renderer's unrelated queue on a timeout or lock.
        renderer.ensure_selected(&media_uri(player))?;
        renderer.stop()
    }
}

fn selected(ticket: &str, position_ms: u32, approved: bool) -> Result<Arc<Player>, String> {
    if !approved {
        return Err(PERMISSION.into());
    }
    let player = current(ticket)?;
    let Asset::Remote(asset) = &player.asset else {
        return Err(PERMISSION.into());
    };
    if !asset.destination_allowed() {
        return Err(PERMISSION.into());
    }
    let quality = asset.quality();
    if quality
        .format
        .as_deref()
        .and_then(VideoStream::progressive_mime)
        .is_none()
        || (position_ms != 0 && !quality.seekable)
    {
        return Err(UNSUPPORTED.into());
    }
    if position_ms > MAX_MS {
        return Err(LIMIT.into());
    }
    let mut outputs = OUTPUTS.lock().map_err(|_| UNAVAILABLE)?;
    outputs.retain(|_, entry| entry.strong_count() > 0);
    if outputs.len() >= MAX_ACTIVE {
        return Err(LIMIT.into());
    }
    let owner = Arc::downgrade(&player);
    if outputs.values().filter_map(Weak::upgrade).any(|p| {
        p.destination
            .as_ref()
            .is_some_and(|s| Weak::ptr_eq(&s.owner, &owner))
            && p.active()
    }) {
        return Err(BUSY.into());
    }
    Ok(player)
}

fn handoff(
    owner: &Arc<Player>,
    renderer: Option<Renderer>,
    position_ms: u32,
) -> Result<String, String> {
    let Asset::Remote(asset) = &owner.asset else {
        return Err(PERMISSION.into());
    };
    if !owner.active() || !asset.destination_allowed() {
        return Err(EXPIRED.into());
    }
    let cast_handle = if renderer.is_some() {
        let mut random = [0; 32];
        getrandom::fill(&mut random).map_err(|_| UNAVAILABLE)?;
        Some(nextreader_source_host::runtime::sha256_hex(&random))
    } else {
        None
    };
    let (local, peer) = match &renderer {
        Some(device) => (device.local, device.peer()),
        None => (Ipv4Addr::LOCALHOST, Ipv4Addr::LOCALHOST),
    };
    let scope = Scope {
        owner: Arc::downgrade(owner),
        peer,
        renderer,
        commands: Mutex::new(()),
        selected: AtomicBool::new(false),
        finished: AtomicBool::new(false),
    };
    let (_, player) = start_listener(Asset::Remote(Arc::clone(asset)), local, Some(scope))?;
    let scope = player.destination.as_ref().ok_or(UNAVAILABLE)?;
    let handle = if let Some(handle) = cast_handle {
        if let Err(error) = scope.play(&player, position_ms) {
            player.stopped.store(true, Ordering::Release);
            return Err(error);
        }
        handle
    } else if position_ms == 0 {
        media_uri(&player)
    } else {
        format!(
            "{}#t={}.{:03}",
            media_uri(&player),
            position_ms / 1000,
            position_ms % 1000
        )
    };
    let mut outputs = OUTPUTS.lock().map_err(|_| UNAVAILABLE)?;
    if !player.active() {
        return Err(EXPIRED.into());
    }
    owner.used.store(true, Ordering::Release);
    outputs.insert(handle.clone(), Arc::downgrade(&player));
    Ok(handle)
}

pub fn external(ticket: &str, position_ms: u32, approved: bool) -> Result<String, String> {
    let _setup = SETUP.try_lock().map_err(|_| BUSY)?;
    let owner = selected(ticket, position_ms, approved)?;
    handoff(&owner, None, position_ms)
}

pub fn cast(
    ticket: &str,
    device_url: &str,
    position_ms: u32,
    approved: bool,
) -> Result<String, String> {
    let _setup = SETUP.try_lock().map_err(|_| BUSY)?;
    let owner = selected(ticket, position_ms, approved)?;
    handoff(&owner, Some(Renderer::connect(device_url)?), position_ms)
}

pub fn control(handle: &str, action: &str, position_ms: u32) -> Result<(), String> {
    let player = OUTPUTS
        .lock()
        .map_err(|_| UNAVAILABLE)?
        .get(handle)
        .and_then(Weak::upgrade)
        .ok_or(EXPIRED)?;
    let scope = player.destination.as_ref().ok_or(EXPIRED)?;
    if action == "active" {
        return scope.allowed(&player);
    }
    let device = scope.renderer.as_ref().ok_or(UNSUPPORTED)?;
    if action == "stop" {
        return scope.stop(&player);
    }
    if !matches!(action, "play" | "pause" | "seek") {
        return Err(INVALID.into());
    }
    if action == "seek"
        && (position_ms > MAX_MS
            || !matches!(&player.asset, Asset::Remote(asset) if asset.quality().seekable))
    {
        return Err(UNSUPPORTED.into());
    }
    let _lock = scope.commands.try_lock().map_err(|_| BUSY)?;
    scope.allowed(&player)?;
    device.ensure_selected(&media_uri(&player))?;
    scope.allowed(&player)?;
    match action {
        "play" => device.play(),
        "pause" => device.pause(),
        "seek" => device.seek(position_ms),
        _ => Err(INVALID.into()),
    }
}

pub fn revoke_destination(handle: &str) -> Result<(), String> {
    let player = OUTPUTS
        .lock()
        .map_err(|_| UNAVAILABLE)?
        .remove(handle)
        .and_then(|w| w.upgrade());
    if let Some(player) = player
        && let Some(scope) = &player.destination
    {
        // Revocation is local and immediate even when the renderer is offline.
        // The listener's shutdown path handles the best-effort remote stop.
        player.stopped.store(true, Ordering::Release);
        if scope.renderer.is_none() {
            scope.finished.store(true, Ordering::Release);
        }
    }
    Ok(())
}
