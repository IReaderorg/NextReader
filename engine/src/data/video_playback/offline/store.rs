use super::{
    BUSY, LIMIT, OfflineEdition, OfflineMedia, STALE, STORAGE, VideoStream, display_edition, issue,
    label, ownership, sidecar,
};
use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    fs::{self, File, OpenOptions},
    io::{ErrorKind, Read, Write},
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, Mutex, MutexGuard, Weak, atomic::AtomicBool},
};

const INDEX: &str = "index.json";
const MAX_INDEX: u64 = 512 * 1024;
const MAX_ITEMS: usize = 128;
const MAX_TOTAL: i64 = 32 * 1024 * 1024 * 1024;

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Record {
    #[serde(rename = "item")]
    pub entry: Entry,
    pub identity: String,
    pub validator: Option<String>,
    pub checksum: Option<String>,
    pub removed: bool,
}

// Keep optional fields inside the extensible v1 "item" object. Older readers
// reject unknown record keys, but can reopen the original media unchanged.
#[derive(Clone, Serialize, Deserialize)]
pub(super) struct Entry {
    #[serde(flatten)]
    pub item: OfflineMedia,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress_key: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timeline_file: Option<sidecar::FileRef>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subtitle_file: Option<sidecar::FileRef>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub extra_subtitles: Vec<sidecar::ExtraCaption>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub caption_nonce: Option<[u8; 16]>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub personal_file: Option<sidecar::FileRef>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub details: Option<OfflineEdition>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Index {
    version: u32,
    rows: Vec<Record>,
}

pub(super) fn digest(value: &str) -> bool {
    value.len() == 64
        && value
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

impl Index {
    fn validate(&self) -> Result<(), String> {
        if self.version != 1 || self.rows.len() > MAX_ITEMS {
            return Err(LIMIT.into());
        }
        let mut ids = HashSet::new();
        let mut resources = HashSet::new();
        let mut reserved = 0;
        for row in &self.rows {
            let item = &row.entry.item;
            if !digest(&item.id)
                || !digest(&row.identity)
                || row
                    .entry
                    .progress_key
                    .as_deref()
                    .is_some_and(|s| !digest(s))
                || item.has_timeline != row.entry.timeline_file.is_some()
                || item.subtitle.is_some() != row.entry.subtitle_file.is_some()
                || (row.entry.personal_file.is_some() && item.state != "ready")
                || item.subtitle.as_deref().is_some_and(|s| !label(s, 256))
                || !ids.insert(&item.id)
                || !resources.insert(&row.identity)
                || !label(&item.title, 512)
                || !label(&item.quality, 256)
                || VideoStream::progressive_mime(&item.format)
                    .is_none_or(|mime| mime.starts_with("audio/") != item.audio_only)
                || !(0..=VideoStream::MAX_BYTES as i64).contains(&item.total)
                || !(0..=item.total).contains(&item.received)
                || row.validator.as_deref().is_some_and(|s| !digest(s))
                || row.checksum.as_deref().is_some_and(|s| !digest(s))
                || row.validator.is_some() != (item.total > 0)
                || row.checksum.is_some() != (item.received > 0)
                || !matches!(
                    item.state.as_str(),
                    "paused" | "ready" | "downloading" | "failed"
                )
                || (item.state == "ready") != (item.total > 0 && item.total == item.received)
                || (item.state == "failed") != item.issue.is_some()
                || item.issue.as_deref().is_some_and(|s| issue(s) != s)
            {
                return Err(STORAGE.into());
            }
            reserved += item.total;
            for file in [
                &row.entry.timeline_file,
                &row.entry.subtitle_file,
                &row.entry.personal_file,
            ]
            .into_iter()
            .flatten()
            {
                reserved += file.size()?;
            }
            let extra = &row.entry.extra_subtitles;
            if extra.len() > sidecar::ExtraSlot::ALL.len()
                || (!extra.is_empty() && row.entry.subtitle_file.is_none())
            {
                return Err(STORAGE.into());
            }
            for (i, track) in extra.iter().enumerate() {
                if !label(&track.language, 256)
                    || row
                        .entry
                        .subtitle_file
                        .as_ref()
                        .is_some_and(|file| file.revision() == track.file.revision())
                    || extra[..i].iter().any(|other| {
                        other.slot == track.slot || other.file.revision() == track.file.revision()
                    })
                {
                    return Err(STORAGE.into());
                }
                reserved += track.file.size()?;
            }
            if reserved > MAX_TOTAL {
                return Err(LIMIT.into());
            }
        }
        Ok(())
    }

    fn read(path: &Path) -> Result<Vec<Record>, String> {
        let file = match ownership::open_single(path, OpenOptions::new().read(true)) {
            Ok(file) => file,
            Err(error) if error.kind() == ErrorKind::NotFound => return Ok(Vec::new()),
            Err(_) => return Err(STORAGE.into()),
        };
        let mut bytes = Vec::new();
        file.take(MAX_INDEX + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| STORAGE)?;
        if bytes.len() as u64 > MAX_INDEX {
            return Err(LIMIT.into());
        }
        let mut index: Self = serde_json::from_slice(&bytes).map_err(|_| STORAGE)?;
        index.validate()?;
        // A restart never sends a network request or reuses stale credentials.
        for row in &mut index.rows {
            // Legacy files lack display context. Only restore safe labels.
            let audio_only = row.entry.item.audio_only;
            row.entry.details = row
                .entry
                .details
                .take()
                .and_then(|details| display_edition(details, audio_only));
            if row.entry.item.state == "downloading" {
                row.entry.item.state = "paused".into();
            }
        }
        Ok(index.rows)
    }
}

pub(super) struct State {
    root: PathBuf,
    pub rows: Vec<Record>,
    pub jobs: HashMap<String, Arc<AtomicBool>>,
    pub readers: HashMap<String, Weak<AtomicBool>>,
    pub subtitle_jobs: HashMap<String, Weak<AtomicBool>>,
}

impl State {
    pub fn path(&self, id: &str) -> PathBuf {
        self.root.join(format!("{id}.data"))
    }

    pub fn position(&self, id: &str) -> Result<usize, String> {
        self.rows
            .iter()
            .position(|row| row.entry.item.id == id && !row.removed)
            .ok_or_else(|| STALE.into())
    }

    pub fn edit(&mut self, edit: impl FnOnce(&mut Vec<Record>)) -> Result<(), String> {
        self.edit_while(edit, || true)
    }

    pub fn edit_while(
        &mut self,
        edit: impl FnOnce(&mut Vec<Record>),
        current: impl FnOnce() -> bool,
    ) -> Result<(), String> {
        let mut next = Index {
            version: 1,
            rows: self.rows.clone(),
        };
        edit(&mut next.rows);
        next.validate()?;
        let bytes = serde_json::to_vec(&next).map_err(|_| STORAGE)?;
        if bytes.len() as u64 > MAX_INDEX {
            return Err(LIMIT.into());
        }
        ensure_media_path(&self.root.join(INDEX))?;
        let mut staged = tempfile::NamedTempFile::new_in(&self.root).map_err(|_| STORAGE)?;
        staged.write_all(&bytes).map_err(|_| STORAGE)?;
        staged.as_file().sync_all().map_err(|_| STORAGE)?;
        // A ticket can close while even a small index is being synced.
        if !current() {
            return Err(STALE.into());
        }
        staged.persist(self.root.join(INDEX)).map_err(|_| STORAGE)?;
        self.rows = next.rows;
        Ok(())
    }

    // The durable tombstone always precedes file removal. A worker retains its
    // slot until its file handle has closed, so it cannot recreate this path.
    pub fn retire(&mut self, id: &str) -> Result<(), String> {
        if self.jobs.contains_key(id)
            || !self.rows.iter().any(|r| r.removed && r.entry.item.id == id)
        {
            return Err(BUSY.into());
        }
        let path = self.path(id);
        remove_single(&path)?;
        sidecar::retire(&path)?;
        self.edit(|rows| rows.retain(|row| row.entry.item.id != id))
    }
}

pub(super) fn remove_single(path: &Path) -> Result<(), String> {
    ensure_media_path(path)?;
    match ownership::open_single(path, OpenOptions::new().read(true)) {
        Ok(file) => {
            drop(file);
            fs::remove_file(path).map_err(|_| STORAGE.into())
        }
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
        Err(_) => Err(STORAGE.into()),
    }
}

fn directory(dir: &Path) -> Result<bool, String> {
    match dir.symlink_metadata() {
        Ok(info) if info.is_dir() && !ownership::link(&info) => Ok(true),
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(false),
        _ => Err(STORAGE.into()),
    }
}

pub(super) fn ensure_media_path(file: &Path) -> Result<(), String> {
    let root = file.parent().ok_or(STORAGE)?;
    if !directory(root)? || root.canonicalize().map_err(|_| STORAGE)? != root {
        return Err(STORAGE.into());
    }
    Ok(())
}

fn lock_issue(error: String) -> String {
    if error == "profile.busy" {
        BUSY.into()
    } else {
        STORAGE.into()
    }
}

// Holding the profile lease keeps a reset from racing an in-flight download.
// The lifetime of the exclusive media lock includes active local decoders.
pub(super) struct Store {
    state: Mutex<State>,
    _profile: Arc<File>,
    _media: File,
}

static STORES: LazyLock<Mutex<HashMap<PathBuf, Weak<Store>>>> = LazyLock::new(Mutex::default);

impl Store {
    pub fn lock(&self) -> Result<MutexGuard<'_, State>, String> {
        self.state.lock().map_err(|_| STORAGE.into())
    }

    pub fn existing(dir: &str) -> Result<Arc<Self>, String> {
        Self::load(dir, false)?.ok_or_else(|| STALE.into())
    }

    pub fn load(dir: &str, create: bool) -> Result<Option<Arc<Self>>, String> {
        let profile = Path::new(dir);
        if !directory(profile)? {
            return Ok(None);
        }
        let profile = profile.canonicalize().map_err(|_| STORAGE)?;
        let root = profile.join("offline-media-v1");
        let mut stores = STORES.lock().map_err(|_| STORAGE)?;
        if let Some(store) = stores.get(&root).and_then(Weak::upgrade) {
            return Ok(Some(store));
        }
        stores.retain(|_, entry| entry.strong_count() > 0);
        let exists = directory(&root)?;
        if !exists && !create {
            return Ok(None);
        }
        let owner = ownership::shared(&profile).map_err(lock_issue)?;
        if !exists {
            fs::create_dir(&root).map_err(|_| STORAGE)?;
        }
        let media = ownership::exclusive(&root).map_err(lock_issue)?;
        let rows = Index::read(&root.join(INDEX))?;
        let mut state = State {
            root: root.clone(),
            rows,
            jobs: HashMap::new(),
            readers: HashMap::new(),
            subtitle_jobs: HashMap::new(),
        };
        let pending: Vec<_> = state
            .rows
            .iter()
            .filter(|r| r.removed)
            .map(|r| r.entry.item.id.clone())
            .collect();
        for id in pending {
            // Failed cleanup stays tombstoned for retry on the next reopen.
            let _ = state.retire(&id);
        }
        let store = Arc::new(Self {
            state: Mutex::new(state),
            _profile: owner,
            _media: media,
        });
        stores.insert(root, Arc::downgrade(&store));
        Ok(Some(store))
    }
}
