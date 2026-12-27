use super::{
    BUSY, LIMIT, NETWORK, OfflineMedia, Record, STALE, STORAGE, Store, UNSUPPORTED, VideoAsset,
    VideoStream, issue, ownership, sha256_hex, sidecar,
    store::{State, ensure_media_path},
};
use sha2::{Digest, Sha256};
use std::{
    fs::{File, OpenOptions},
    io::{Read, Write},
    path::PathBuf,
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    thread,
    time::Instant,
};

const CHUNK: u64 = 2 * 1024 * 1024;
static WORKERS: AtomicUsize = AtomicUsize::new(0);
static SUBTITLES: AtomicUsize = AtomicUsize::new(0);

pub(super) struct Slot(&'static AtomicUsize);

impl Drop for Slot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

impl Slot {
    pub fn reserve() -> Result<Self, String> {
        Self::claim(&WORKERS)
    }

    // A selected subtitle can be saved while two streams are downloading.
    // A cancelled read still occupies its slot until the transport returns.
    pub fn subtitle() -> Result<Self, String> {
        Self::claim(&SUBTITLES)
    }

    fn claim(counter: &'static AtomicUsize) -> Result<Self, String> {
        counter
            .fetch_update(Ordering::AcqRel, Ordering::Acquire, |n| {
                (n < 2).then_some(n + 1)
            })
            .map_err(|_| BUSY)?;
        Ok(Self(counter))
    }

    pub fn launch(
        self,
        store: &Arc<Store>,
        state: &mut State,
        asset: Arc<VideoAsset>,
        row: Record,
    ) -> Result<OfflineMedia, String> {
        let item = row.entry.item.clone();
        let cancel = Arc::new(AtomicBool::new(false));
        let mut job = Job {
            store: Arc::clone(store),
            path: state.path(&item.id),
            asset,
            row,
            cancel: Arc::clone(&cancel),
        };
        state.jobs.insert(item.id.clone(), cancel.clone());
        let started = thread::Builder::new()
            .name("offline-media".into())
            .spawn(move || {
                let _slot = self;
                let result = job.download();
                if let Ok(mut state) = job.store.lock() {
                    finish(
                        &mut state,
                        &job.row.entry.item.id,
                        &job.cancel,
                        result.err(),
                    );
                }
            });
        if started.is_err() {
            finish(state, &item.id, &cancel, Some(BUSY.into()));
            return Err(BUSY.into());
        }
        Ok(item)
    }
}

fn finish(state: &mut State, id: &str, cancel: &Arc<AtomicBool>, error: Option<String>) {
    if !state
        .jobs
        .get(id)
        .is_some_and(|job| Arc::ptr_eq(job, cancel))
    {
        return;
    }
    state.jobs.remove(id);
    let Ok(index) = state.position(id) else {
        let _ = state.retire(id);
        return;
    };
    if state.rows[index].entry.item.state != "downloading" {
        return;
    }
    let mut item = state.rows[index].entry.item.clone();
    if cancel.load(Ordering::Acquire) {
        item.state = "paused".into();
    } else {
        item.state = "failed".into();
        item.issue = Some(issue(error.as_deref().unwrap_or(STORAGE)).into());
    }
    if state
        .edit(|rows| rows[index].entry.item = item.clone())
        .is_err()
    {
        // A full disk can prevent recording the failure. Keep the durable
        // checkpoint intact, and report it as paused on the next reopen.
        state.rows[index].entry.item = item;
    }
}

struct Job {
    store: Arc<Store>,
    path: PathBuf,
    asset: Arc<VideoAsset>,
    row: Record,
    cancel: Arc<AtomicBool>,
}

fn checksum(hash: &Sha256) -> String {
    sha256_hex(&hash.clone().finalize())
}

impl Job {
    fn active(&self) -> Result<(), String> {
        if self.cancel.load(Ordering::Acquire) {
            Err(STALE.into())
        } else {
            Ok(())
        }
    }

    fn checkpoint(&self) -> Result<(), String> {
        let mut state = self.store.lock()?;
        self.active()?;
        let id = &self.row.entry.item.id;
        let index = state.position(id)?;
        if !state
            .jobs
            .get(id)
            .is_some_and(|job| Arc::ptr_eq(job, &self.cancel))
        {
            return Err(STALE.into());
        }
        // Subtitle publication can happen between range requests. Never
        // replace its newer reference with our earlier worker snapshot.
        state.edit(|rows| {
            let row = &mut rows[index];
            row.validator.clone_from(&self.row.validator);
            row.checksum.clone_from(&self.row.checksum);
            row.entry.item.total = self.row.entry.item.total;
            row.entry.item.received = self.row.entry.item.received;
            row.entry.item.state.clone_from(&self.row.entry.item.state);
        })
    }

    fn save_timeline(&self) -> Result<(), String> {
        if self.row.entry.timeline_file.is_some() {
            return Ok(());
        }
        let Some(payload) = sidecar::guide(self.asset.timeline())? else {
            return Ok(());
        };
        if !self.asset.still_allowed() {
            return Err(STALE.into());
        }
        let mut state = self.store.lock()?;
        self.active()?;
        let id = &self.row.entry.item.id;
        let index = state.position(id)?;
        if !state
            .jobs
            .get(id)
            .is_some_and(|job| Arc::ptr_eq(job, &self.cancel))
        {
            return Err(STALE.into());
        }
        sidecar::publish_guide(&mut state, index, payload)
    }

    fn partial(&self, hash: &mut Sha256, buf: &mut [u8]) -> Result<File, String> {
        let mut remaining = self.row.entry.item.received as u64;
        let mut options = OpenOptions::new();
        options.read(true).write(true).create(remaining == 0);
        ensure_media_path(&self.path)?;
        let mut file = ownership::open_single(&self.path, &mut options).map_err(|_| STORAGE)?;
        let len = file.metadata().map_err(|_| STORAGE)?.len();
        if len < remaining || len > (remaining + CHUNK).min(self.row.entry.item.total as u64) {
            return Err(STALE.into());
        }
        // A process may have stopped after writing bytes but before publishing
        // their checkpoint. Trust only the committed, matching prefix.
        while remaining != 0 {
            self.active()?;
            let count = remaining.min(buf.len() as u64) as usize;
            file.read_exact(&mut buf[..count]).map_err(|_| STORAGE)?;
            hash.update(&buf[..count]);
            remaining -= count as u64;
        }
        if self
            .row
            .checksum
            .as_ref()
            .is_some_and(|expected| *expected != checksum(hash))
        {
            return Err(STALE.into());
        }
        Ok(file)
    }

    fn next_range(&mut self) -> Result<VideoStream, String> {
        self.active()?;
        let start = self.row.entry.item.received as u64;
        let end = (start + CHUNK).min(VideoStream::MAX_BYTES) - 1;
        let range = format!("bytes={start}-{end}");
        let stream = self
            .asset
            .open_while(Some(&range), None, &|| self.active().is_ok())?;
        self.active()?;
        if !self.asset.still_allowed() {
            return Err(STALE.into());
        }
        let validator = stream.validator.as_ref().ok_or(UNSUPPORTED)?;
        let total = stream
            .content_range
            .as_deref()
            .and_then(|value| value.split_once('/'))
            .and_then(|(_, size)| size.parse::<u64>().ok())
            .ok_or(UNSUPPORTED)?;
        // The stream owner already matched the requested bounds, origin and
        // MIME type. Keep a strong, resource-scoped validator for every page.
        if total > VideoStream::MAX_BYTES
            || stream.length == 0
            || stream.length > CHUNK
            || start + stream.length > total
        {
            return Err(LIMIT.into());
        }
        if VideoStream::progressive_mime(&self.row.entry.item.format) != Some(stream.mime.as_str())
        {
            return Err(STALE.into());
        }
        if let Some(expected) = &self.row.validator {
            if validator != expected || total != self.row.entry.item.total as u64 {
                return Err(STALE.into());
            }
        } else {
            self.row.validator = Some(validator.clone());
            self.row.entry.item.total = total as i64;
            self.checkpoint()?;
        }
        Ok(stream)
    }

    fn download(&mut self) -> Result<(), String> {
        self.active()?;
        self.save_timeline()?;
        let mut hash = Sha256::new();
        let mut buf = [0; 64 * 1024];
        let (mut output, mut stream) = if self.row.validator.is_some() {
            let file = self.partial(&mut hash, &mut buf)?;
            (file, self.next_range()?)
        } else {
            let first = self.next_range()?;
            ensure_media_path(&self.path)?;
            let file =
                ownership::open_single(&self.path, OpenOptions::new().write(true).create_new(true))
                    .map_err(|_| STORAGE)?;
            (file, first)
        };
        loop {
            let mut left = stream.length;
            let mut checked = Instant::now();
            while left != 0 {
                self.active()?;
                let count = left.min(buf.len() as u64) as usize;
                let n = stream.body.read(&mut buf[..count]).map_err(|_| NETWORK)?;
                if n == 0 {
                    return Err(NETWORK.into());
                }
                self.active()?;
                if checked.elapsed() >= super::super::RECHECK {
                    if !self.asset.still_allowed() {
                        return Err(STALE.into());
                    }
                    checked = Instant::now();
                }
                output.write_all(&buf[..n]).map_err(|_| STORAGE)?;
                hash.update(&buf[..n]);
                left -= n as u64;
            }
            self.active()?;
            let received = self.row.entry.item.received + stream.length as i64;
            if output.metadata().map_err(|_| STORAGE)?.len() != received as u64 {
                return Err(STALE.into());
            }
            output.sync_data().map_err(|_| STORAGE)?;
            if !self.asset.still_allowed() {
                return Err(STALE.into());
            }
            self.row.entry.item.received = received;
            self.row.checksum = Some(checksum(&hash));
            let ready = received == self.row.entry.item.total;
            if ready {
                self.row.entry.item.state = "ready".into();
            }
            self.checkpoint()?;
            if ready {
                return Ok(());
            }
            stream = self.next_range()?;
        }
    }
}
