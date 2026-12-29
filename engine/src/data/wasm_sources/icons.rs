//! Optional repository artwork. A reviewed row grants only its own HTTPS
//! resource for this profile, independently of source and cover permissions.
use super::{
    HttpTransport, NetworkPolicy, SourceInstaller, sha256_hex, source_guard,
    validate_public_https_url,
};
use crate::data::{cover, ownership};
use omnira_source_host::http::UreqTransport;
use omnira_source_host::repository::{
    InstalledWasmSource, MAX_ICON_BYTES, RepositoryIcon, is_valid_source_id,
    parse_repository_with_icons,
};
use std::collections::{BTreeMap, VecDeque};
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::{Duration, Instant};

#[cfg(test)]
mod tests;

const TTL: Duration = Duration::from_secs(300);
pub(super) const CONFLICT: &str = "source.conflict";
const MAX_RECORDS: usize = 64;
const HEADER: usize = 64;
static REVIEWS: Mutex<VecDeque<Arc<Review>>> = Mutex::new(VecDeque::new());
static PREVIEWS: [Mutex<()>; 8] = [const { Mutex::new(()) }; 8];
static SLOTS: [Mutex<()>; 2] = [Mutex::new(()), Mutex::new(())];
pub(super) static TRANSPORT: LazyLock<UreqTransport> = LazyLock::new(UreqTransport::new);

struct Review {
    scope: String,
    profile: String,
    issued: Instant,
    rows: BTreeMap<String, RepositoryIcon>,
    ready: Mutex<VecDeque<(String, Arc<Artwork>)>>,
}

struct Artwork {
    encoded: Vec<u8>,
    thumbnail: Vec<u8>,
}

pub(super) struct Prepared {
    review: Arc<Review>,
    id: String,
    art: Arc<Artwork>,
}

pub(super) fn scope(dir: &str, url: &str) -> Option<String> {
    if dir.is_empty()
        || dir.len() > 4096
        || url.len() > 4096
        || dir.contains('\0')
        || url.contains(char::is_control)
        || url.contains('\\')
    {
        return None;
    }
    let canonical = validate_public_https_url(url).ok()?;
    Some(sha256_hex(format!("{dir}\0{canonical}").as_bytes()))
}

impl Review {
    fn current(&self) -> bool {
        self.issued.elapsed() < TTL
            && REVIEWS
                .lock()
                .is_ok_and(|rows| rows.iter().any(|row| std::ptr::eq(row.as_ref(), self)))
    }

    fn image(&self, id: &str) -> Option<Arc<Artwork>> {
        self.ready
            .lock()
            .ok()?
            .iter()
            .find(|(key, _)| key == id)
            .map(|(_, art)| Arc::clone(art))
    }
}

pub(super) fn revoke(dir: &str, url: &str) {
    let Some(key) = scope(dir, url) else { return };
    if let Ok(mut rows) = REVIEWS.lock() {
        rows.retain(|row| row.scope != key);
    }
}

pub(super) fn clear_reviews(dir: &str) {
    let profile = sha256_hex(dir.as_bytes());
    if let Ok(mut rows) = REVIEWS.lock() {
        rows.retain(|row| row.profile != profile);
    }
}

pub(super) fn review(
    dir: &str,
    url: &str,
    project: impl FnOnce() -> Result<Vec<Vec<u8>>, String>,
    publish: impl FnOnce() -> Result<(), String>,
) -> Result<super::WasmRepoIndex, String> {
    let key = scope(dir, url).ok_or(CONFLICT)?;
    let issued = Instant::now();
    let previous = REVIEWS
        .lock()
        .map_err(|_| CONFLICT)?
        .iter()
        .find(|row| row.scope == key)
        .cloned();
    let pages = project()?;
    if pages.len() > 1 + omnira_source_host::repository::index_groups::MAX_CHILDREN {
        return Err(CONFLICT.into());
    }
    let mut pages = pages.into_iter().map(|raw| {
        let (parsed, icons) = parse_repository_with_icons(&raw, url)?;
        super::map_index(parsed, &raw).map(|mapped| (mapped, icons))
    });
    let (mut index, mut icons) = pages.next().ok_or(CONFLICT)??;
    for next in pages {
        let (part, artwork) = next?;
        index.sources.extend(part.sources);
        icons.extend(artwork);
    }

    // Keep the last good review usable until both projections have passed.
    let _guard = super::source_write_guard();
    let mut rows = REVIEWS.lock().map_err(|_| CONFLICT)?;
    if issued.elapsed() >= TTL
        || rows.iter().any(|row| {
            row.scope == key && previous.as_ref().is_none_or(|old| !Arc::ptr_eq(row, old))
        })
    {
        return Err(CONFLICT.into());
    }
    publish()?;
    let profile = sha256_hex(dir.as_bytes());
    rows.retain(|row| row.scope != key && row.issued.elapsed() < TTL);
    let mut same_profile = rows.iter().filter(|row| row.profile == profile).count();
    while same_profile >= 4 {
        let Some(pos) = rows.iter().position(|row| row.profile == profile) else {
            break;
        };
        rows.remove(pos);
        same_profile -= 1;
    }
    while rows.len() >= 64 {
        rows.pop_front();
    }
    rows.push_back(Arc::new(Review {
        scope: key,
        profile,
        issued,
        rows: icons,
        ready: Mutex::default(),
    }));
    Ok(index)
}

pub fn repository_icon(
    dir: &str,
    repository_url: &str,
    source_id: &str,
    module_sha256: &str,
    icon_url: &str,
) -> Result<Option<Vec<u8>>, String> {
    let Some(_preview) = PREVIEWS.iter().find_map(|s| s.try_lock().ok()) else {
        return Ok(None);
    };
    Ok(prepare(
        dir,
        repository_url,
        source_id,
        module_sha256,
        icon_url,
        &*TRANSPORT,
    )
    .map(|p| p.art.thumbnail.clone()))
}

pub(super) fn prepare(
    dir: &str,
    repo: &str,
    id: &str,
    module: &str,
    url: &str,
    transport: &dyn HttpTransport,
) -> Option<Prepared> {
    if repo.len() > 4096 || url.len() > 4096 || !is_valid_source_id(id) || module.len() != 64 {
        return None;
    }
    let key = scope(dir, repo)?;
    let review = REVIEWS
        .lock()
        .ok()?
        .iter()
        .find(|row| row.scope == key)
        .cloned()?;
    let spec = review.rows.get(id)?;
    if spec.module_sha256 != module || spec.url != url || !review.current() {
        return None;
    }
    let art = if let Some(art) = review.image(id) {
        art
    } else {
        // Never hold the installation or receipt lock during HTTP or decode.
        // The same reviewed module always queues behind its own fetch.
        let slot = usize::from(module.as_bytes()[0]) % SLOTS.len();
        let _slot = SLOTS[slot].lock().ok()?;
        if !review.current() {
            return None;
        }
        if let Some(art) = review.image(id) {
            art
        } else {
            let art = Arc::new(download(spec, transport)?);
            let mut ready = review.ready.lock().ok()?;
            if ready.len() >= 4 {
                ready.pop_front();
            }
            ready.push_back((id.to_owned(), Arc::clone(&art)));
            art
        }
    };
    review.current().then(|| Prepared {
        review,
        id: id.to_owned(),
        art,
    })
}

fn download(icon: &RepositoryIcon, transport: &dyn HttpTransport) -> Option<Artwork> {
    let url = validate_public_https_url(&icon.url).ok()?;
    let origin = NetworkPolicy::canonical_origin(&url).ok()?;
    let approved = NetworkPolicy::strict(vec![origin])
        .validate_request_url(&icon.url, false)
        .ok()?;
    let response = transport
        .send_once(
            &approved,
            "GET",
            &[
                ("Accept".into(), "image/png".into()),
                ("Accept-Encoding".into(), "identity".into()),
            ],
            None,
            Duration::from_secs(8),
            icon.size.unwrap_or(MAX_ICON_BYTES),
        )
        .ok()?;
    let bytes = response.body;
    if response.status != 200
        || bytes.len() > MAX_ICON_BYTES
        || icon.size.is_some_and(|size| size != bytes.len())
        || icon
            .sha256
            .as_ref()
            .is_some_and(|digest| digest != &sha256_hex(&bytes))
    {
        return None;
    }
    Some(Artwork {
        thumbnail: thumbnail(&bytes)?,
        encoded: bytes,
    })
}

fn thumbnail(bytes: &[u8]) -> Option<Vec<u8>> {
    if bytes.len() > MAX_ICON_BYTES || !matches!(cover::cover_media(bytes), Some(("png", _))) {
        return None;
    }
    for offset in [16, 20] {
        let side = u32::from_be_bytes(bytes.get(offset..offset + 4)?.try_into().ok()?);
        if !(1..=256).contains(&side) {
            return None;
        }
    }
    // Existing bounded static decoder checks the complete image and removes metadata.
    cover::thumbnail(bytes)
        .ok()
        .filter(|data| data.len() <= 320 * 1024)
}

fn cache_path(dir: &str, id: &str, create: bool) -> Option<PathBuf> {
    if !is_valid_source_id(id) {
        return None;
    }
    let root = Path::new(dir);
    let meta = root.symlink_metadata().ok()?;
    if !meta.is_dir() || ownership::link(&meta) {
        return None;
    }
    let folder = root.join("source-icons-v1");
    if create
        && let Err(error) = fs::create_dir(&folder)
        && error.kind() != std::io::ErrorKind::AlreadyExists
    {
        return None;
    }
    let meta = folder.symlink_metadata().ok()?;
    if !meta.is_dir() || ownership::link(&meta) {
        return None;
    }
    Some(folder.join(sha256_hex(id.as_bytes())))
}

fn binding(dir: &str, row: &InstalledWasmSource, encoded: &[u8]) -> Option<String> {
    let repo = scope(dir, row.repository_url.as_deref()?)?;
    Some(sha256_hex(
        format!(
            "{}\0{}\0{}\0{}",
            row.id,
            row.sha256,
            repo,
            sha256_hex(encoded)
        )
        .as_bytes(),
    ))
}

pub(super) fn remove(dir: &str, id: &str) {
    if let Some(path) = cache_path(dir, id, false) {
        let _ = fs::remove_file(path);
    }
}

// Called under the installation write guard only after the module commits.
// An absent, expired or failed icon cannot retain stale art for a reinstall.
pub(super) fn replace(dir: &str, row: &InstalledWasmSource, prepared: Option<Prepared>) {
    if prepared.and_then(|p| save(dir, row, p)).is_none() {
        remove(dir, &row.id);
    }
}

fn save(dir: &str, row: &InstalledWasmSource, p: Prepared) -> Option<()> {
    if p.id != row.id
        || p.review.scope != scope(dir, row.repository_url.as_deref()?)?
        || p.review.rows.get(&p.id)?.module_sha256 != row.sha256
        || !p.review.current()
    {
        return None;
    }
    let path = cache_path(dir, &row.id, true)?;
    let folder = path.parent()?;
    if !path.exists() && fs::read_dir(folder).ok()?.take(MAX_RECORDS).count() >= MAX_RECORDS {
        return None;
    }
    let mut temp = tempfile::NamedTempFile::new_in(folder).ok()?;
    temp.write_all(binding(dir, row, &p.art.encoded)?.as_bytes())
        .ok()?;
    temp.write_all(&p.art.encoded).ok()?;
    temp.as_file().sync_all().ok()?;
    if !p.review.current() {
        return None;
    }
    temp.persist(&path).ok()?;
    Some(())
}

fn open_record(dir: &str, id: &str) -> Option<fs::File> {
    ownership::open_single(&cache_path(dir, id, false)?, OpenOptions::new().read(true)).ok()
}

fn matches_revision(dir: &str, id: &str, expected: &[u8; HEADER]) -> bool {
    let mut revision = [0; HEADER];
    open_record(dir, id)
        .is_some_and(|mut file| file.read_exact(&mut revision).is_ok() && &revision == expected)
}

fn cached(dir: &str, row: &InstalledWasmSource) -> Option<(Vec<u8>, [u8; HEADER])> {
    if !row.enabled || row.repository_url.is_none() {
        return None;
    }
    let mut file = open_record(dir, &row.id)?;
    let mut revision = [0; HEADER];
    file.read_exact(&mut revision).ok()?;
    let mut encoded = Vec::new();
    file.take((MAX_ICON_BYTES + 1) as u64)
        .read_to_end(&mut encoded)
        .ok()?;
    if encoded.len() > MAX_ICON_BYTES
        || revision.as_slice() != binding(dir, row, &encoded)?.as_bytes()
    {
        return None;
    }
    Some((thumbnail(&encoded)?, revision))
}

/// Installed source lists are strictly offline. No grant or browser is opened.
pub fn source_icon(
    dir: &str,
    source_id: &str,
    module_sha256: &str,
) -> Result<Option<Vec<u8>>, String> {
    // Most legacy and local installations have no icon. Skip registry and
    // module reads on this common path, including a completely fresh profile.
    if cache_path(dir, source_id, false)
        .and_then(|path| path.symlink_metadata().ok())
        .is_none_or(|meta| !meta.is_file() || ownership::link(&meta))
    {
        return Ok(None);
    }
    let installer = SourceInstaller::new(dir);
    let current = || installer.installed_source_bounded(source_id, 8 * 1024 * 1024);
    let row = {
        let _guard = source_guard();
        let Some(row) = current()? else {
            return Ok(None);
        };
        if row.sha256 != module_sha256 {
            return Ok(None);
        }
        row
    };
    let Some((bytes, revision)) = cached(dir, &row) else {
        return Ok(None);
    };
    let _guard = source_guard();
    if current()?.as_ref() != Some(&row)
        || !matches_revision(dir, source_id, &revision)
        || installer.read_wasm(source_id).is_err()
    {
        return Ok(None);
    }
    Ok(Some(bytes))
}
