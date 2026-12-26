//! Catalog snapshot from https://fonts.google.com/metadata/fonts. Only open
//! families, script tags and static style metadata are bundled. Never send
//! local search strings, book text, user samples or credentials to a provider.
use super::{INVALID, IO, LIMIT, MAX_BYTES, MAX_RECORDS, SqliteLibrary};
use crate::data::service_http::{provider_bytes, send_bytes_timeout};
use crate::data::wasm_sources::jobs::{self, Job};
use crate::domain::reader_font::{
    ReaderFontDownload, ReaderFontFamily, ReaderFontInfo, ReaderFontPage, ReaderFontQuery,
};
use flate2::read::GzDecoder;
use rusqlite::{Connection, OptionalExtension, TransactionBehavior};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeSet, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;
use url::Url;

mod specimen;

const KEY: &str = "nextreader.fontShelf.v1";
const NETWORK: &str = "font.network";
const PAGE: usize = 40;
// The preview and the explicit download can run together, but a burst of
// scrolling or variant changes must never occupy the whole engine pool.
static DOWNLOAD: Mutex<()> = Mutex::new(());
static PREVIEW: Mutex<()> = Mutex::new(());

#[derive(Deserialize)]
struct Family {
    name: String,
    category: String,
    variants: Vec<String>,
    scripts: Vec<String>,
    rank: i32,
    added: Option<String>,
}

fn index() -> Result<&'static [Family], String> {
    static DATA: OnceLock<Option<Vec<Family>>> = OnceLock::new();
    DATA.get_or_init(|| {
        let bytes = include_bytes!("../google_fonts.json.gz");
        serde_json::from_reader(GzDecoder::new(&bytes[..])).ok()
    })
    .as_deref()
    .ok_or_else(|| INVALID.into())
}

// Only the embedded catalog is shared. Stable sorts keep its alphabetical
// order for equal ranks or dates, including families without an added date.
fn ordered_indices(data: &[Family], order: &str) -> Result<impl Iterator<Item = usize>, String> {
    static POPULAR: OnceLock<Vec<usize>> = OnceLock::new();
    static NEWEST: OnceLock<Vec<usize>> = OnceLock::new();
    let order = match order {
        "name" => None,
        "popular" => Some(POPULAR.get_or_init(|| {
            let mut ids: Vec<_> = (0..data.len()).collect();
            ids.sort_by_key(|&i| data[i].rank);
            ids
        })),
        "newest" => Some(NEWEST.get_or_init(|| {
            let mut ids: Vec<_> = (0..data.len()).collect();
            ids.sort_by(|&a, &b| data[b].added.cmp(&data[a].added));
            ids
        })),
        _ => return Err(INVALID.into()),
    };
    Ok((0..data.len()).map(move |i| order.map_or(i, |ids| ids[i])))
}

fn find(name: &str, variant: Option<&str>) -> Result<&'static Family, String> {
    index()?
        .iter()
        .find(|f| f.name == name && variant.is_none_or(|v| f.variants.iter().any(|s| s == v)))
        .ok_or_else(|| INVALID.into())
}

#[derive(Default, Deserialize, Serialize)]
struct Shelf {
    downloads: Vec<ReaderFontDownload>,
    favorites: BTreeSet<String>,
}

fn shelf(conn: &Connection) -> Result<Shelf, String> {
    let raw: Option<String> = conn.query_row(
        "SELECT CASE WHEN octet_length(value_json)<=262144 THEN value_json END FROM app_kv WHERE key=?1",
        [KEY], |row| row.get(0)).optional().map_err(|_| IO)?;
    let Some(raw) = raw else {
        return Ok(Shelf::default());
    };
    let text: String = serde_json::from_str(&raw).map_err(|_| INVALID)?;
    let stored: Shelf = serde_json::from_str(&text).map_err(|_| INVALID)?;
    if stored.downloads.len() > MAX_RECORDS
        || stored.downloads.iter().any(|item| {
            !super::valid_digest(&item.info.digest)
                || item.family.len() > 384
                || item.variant.len() > 8
        })
    {
        return Err(INVALID.into());
    }
    Ok(stored)
}

pub(super) fn retain_downloads(
    conn: &Connection,
    keep: &mut HashSet<String>,
) -> Result<(), String> {
    keep.extend(shelf(conn)?.downloads.into_iter().map(|d| d.info.digest));
    Ok(())
}

fn edit(db: &str, change: impl FnOnce(&mut Shelf) -> Result<(), String>) -> Result<(), String> {
    let mut lib = SqliteLibrary::open(db)?;
    let tx = lib
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| IO)?;
    let mut state = shelf(&tx)?;
    change(&mut state)?;
    store(&tx, &state)?;
    tx.commit().map_err(|_| IO.into())
}

fn store(tx: &Connection, state: &Shelf) -> Result<(), String> {
    let text = serde_json::to_string(state).map_err(|_| INVALID)?;
    let json = serde_json::to_string(&text).map_err(|_| INVALID)?;
    if json.len() > 262144 || state.downloads.len() > MAX_RECORDS {
        return Err(LIMIT.into());
    }
    tx.execute("INSERT INTO app_kv(key,value_type,value_json) VALUES(?1,'String',?2)
        ON CONFLICT(key) DO UPDATE SET value_type=excluded.value_type,value_json=excluded.value_json,updated_at=unixepoch('subsec')",
        [KEY,&json]).map_err(|_|IO)?;
    Ok(())
}

pub(crate) fn catalog(db: &str, query: ReaderFontQuery) -> Result<ReaderFontPage, String> {
    if query.search.len() > 512 || query.category.len() > 64 || query.script.len() > 64 {
        return Err(INVALID.into());
    }
    let state = shelf(SqliteLibrary::open(db)?.connection())?;
    if query.order == "saved" {
        return Ok(ReaderFontPage {
            families: Vec::new(),
            scripts: Vec::new(),
            total: 0,
            downloads: state.downloads,
        });
    }
    let data = index()?;
    let ordered = ordered_indices(data, &query.order)?;
    let needle = query.search.trim().to_lowercase();
    static NAMES: OnceLock<Vec<String>> = OnceLock::new();
    let names = (!needle.is_empty())
        .then(|| NAMES.get_or_init(|| data.iter().map(|f| f.name.to_lowercase()).collect()));
    let describe = |i: usize| {
        let family = &data[i];
        ReaderFontFamily {
            name: family.name.clone(),
            category: family.category.clone(),
            favorite: state.favorites.contains(&family.name),
            variants: family.variants.clone(),
        }
    };
    let (families, total) = if names.is_none()
        && !query.favorites_only
        && query.category.is_empty()
        && query.script.is_empty()
    {
        let page = ordered.skip(query.offset as usize).take(PAGE).map(describe);
        (page.collect(), data.len() as u32)
    } else {
        let mut families = Vec::with_capacity(PAGE);
        let mut total = 0u32;
        for i in ordered {
            let f = &data[i];
            if (query.favorites_only && !state.favorites.contains(&f.name))
                || (!query.category.is_empty() && f.category != query.category)
                || (!query.script.is_empty() && !f.scripts.contains(&query.script))
                || names.is_some_and(|folded| !folded[i].contains(&needle))
            {
                continue;
            }
            if total >= query.offset && families.len() < PAGE {
                families.push(describe(i));
            }
            total += 1;
        }
        (families, total)
    };
    static SCRIPTS: OnceLock<Vec<String>> = OnceLock::new();
    let scripts = if query.offset == 0 {
        SCRIPTS
            .get_or_init(|| {
                data.iter()
                    .flat_map(|f| f.scripts.iter())
                    .collect::<BTreeSet<_>>()
                    .into_iter()
                    .cloned()
                    .collect()
            })
            .clone()
    } else {
        Vec::new()
    };
    Ok(ReaderFontPage {
        families,
        total,
        scripts,
        downloads: state.downloads,
    })
}

pub(crate) fn favorite(db: &str, family: &str, value: bool) -> Result<(), String> {
    find(family, None)?;
    edit(db, |s| {
        if value {
            s.favorites.insert(family.to_owned());
        } else {
            s.favorites.remove(family);
        }
        Ok(())
    })
}

pub(crate) fn forget(db: &str, digest: &str) -> Result<(), String> {
    if !super::valid_digest(digest) {
        return Err(INVALID.into());
    }
    // Match save_with's lock order. Verify only this face before taking the
    // SQLite write lock, then hold the shelf edit open through the unlink.
    let _writer = super::WRITER.lock().map_err(|_| IO)?;
    let folder = super::directory(db, true)?.ok_or(IO)?;
    let _lock = super::lock(&folder)?;
    let path = folder.join(format!("{digest}.nrf"));
    let original = super::metadata(&path)?
        .map(|info| super::owned(&path, digest).map(|file| (info, file)))
        .transpose()?;

    let mut lib = SqliteLibrary::open(db)?;
    let tx = lib
        .connection()
        .transaction_with_behavior(TransactionBehavior::Immediate)
        .map_err(|_| IO)?;
    let mut state = shelf(&tx)?;
    let index = state
        .downloads
        .iter()
        .position(|row| row.info.digest == digest)
        .ok_or(INVALID)?;
    state.downloads.remove(index);
    store(&tx, &state)?;

    let mut retained = HashSet::new();
    super::active(&tx, &mut retained)?;
    let removal = original.filter(|_| {
        !retained.contains(digest) && !state.downloads.iter().any(|row| row.info.digest == digest)
    });
    if let Some((info, _)) = &removal
        && !super::remove_unchanged(&path, info)?
    {
        return Err(IO.into());
    }
    if tx.commit().is_err() {
        // Never overwrite a replacement when restoring a rolled-back entry.
        if let Some((_, file)) = removal {
            super::publish(&path, digest, &file.data, false)?;
        }
        return Err(IO.into());
    }
    Ok(())
}

pub(crate) fn keep_import(db: &str, digest: &str) -> Result<(), String> {
    let data = super::read(db, digest, None, None)?.ok_or(INVALID)?;
    super::save_with(db, &data, Some(digest), |info| {
        edit(db, |s| {
            if !s.downloads.iter().any(|d| d.info.digest == digest) {
                s.downloads.push(ReaderFontDownload {
                    family: info.name.clone(),
                    variant: String::new(),
                    info: info.clone(),
                });
            }
            Ok(())
        })
    })?;
    Ok(())
}

fn get(
    url: &Url,
    limit: usize,
    seconds: u64,
    cancel: Option<&AtomicBool>,
) -> Result<Vec<u8>, String> {
    let timeout = Duration::from_secs(seconds);
    // Both paths only receive the fixed CSS endpoint or the checked asset URL.
    let (status, bytes) = if let Some(flag) = cancel {
        provider_bytes("GET", url.as_str(), &[], None, limit, timeout, flag)?
    } else {
        send_bytes_timeout("GET", url.as_str(), &[], None, limit, timeout)?
    };
    if status != 200 || bytes.is_empty() {
        return Err(NETWORK.into());
    }
    Ok(bytes)
}

fn fetch(
    family: &Family,
    variant: &str,
    sample: Option<&str>,
    cancel: Option<&AtomicBool>,
) -> Result<Vec<u8>, String> {
    let mut css = Url::parse("https://fonts.googleapis.com/css2").map_err(|_| INVALID)?;
    let style = match variant.strip_suffix('i') {
        Some(weight) => format!("ital,wght@1,{weight}"),
        None => format!("wght@{variant}"),
    };
    css.query_pairs_mut()
        .append_pair("family", &format!("{}:{style}", family.name));
    if let Some(text) = sample {
        css.query_pairs_mut().append_pair("text", text);
    }
    let response = get(&css, 64 * 1024, 10, cancel)?;
    let css = std::str::from_utf8(&response).map_err(|_| INVALID)?;
    let mut sources = css.split("url(").skip(1);
    let (raw, format) = sources
        .next()
        .and_then(|s| s.split_once(')'))
        .ok_or(INVALID)?;
    if sources.next().is_some() || !format.contains("truetype") {
        return Err(INVALID.into());
    }
    let target = Url::parse(raw.trim_matches(['\'', '"'])).map_err(|_| INVALID)?;
    if target.origin().ascii_serialization() != "https://fonts.gstatic.com"
        || !target.username().is_empty()
        || target.password().is_some()
        || if sample.is_some() {
            target.path() != "/l/font"
        } else {
            !target.path().starts_with("/s/")
        }
    {
        return Err(INVALID.into());
    }
    if sample.is_some() {
        get(&target, 512 * 1024, 12, cancel)
    } else {
        get(&target, MAX_BYTES, 40, cancel)
    }
}

pub(crate) fn download(db: &str, name: &str, variant: &str) -> Result<ReaderFontInfo, String> {
    let family = find(name, Some(variant))?;
    let _slot = DOWNLOAD.try_lock().map_err(|_| "font.busy")?;
    let bytes = fetch(family, variant, None, None)?;
    publish(db, name, variant, &bytes)
}

fn request_key(scope: &str, db: &str, operation: &str) -> Result<String, String> {
    if !(16..=96).contains(&operation.len())
        || !operation
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-'))
    {
        return Err(INVALID.into());
    }
    // A profile may have multiple windows showing the same style. Only the
    // caller holding this request's opaque ID can cancel its transfer.
    Ok(super::sha256_hex(
        format!("font/{scope}/{db}/{operation}").as_bytes(),
    ))
}

fn start_request(scope: &str, db: &str, operation: &str) -> Result<Option<Job>, String> {
    match Job::start_scoped(request_key(scope, db, operation)?) {
        Ok(job) => Ok(Some(job)),
        Err(error) if error == "source.cancelled" => Ok(None),
        Err(_) => Err("font.busy".into()),
    }
}

fn finish_request<T>(job: Job, result: Result<T, String>) -> Result<Option<T>, String> {
    // Unregister under the shared job lock before reading the final flag.
    // A cancellation that won the race suppresses both stale bytes and errors.
    let cancelled = Arc::clone(&job.0);
    drop(job);
    if cancelled.load(Ordering::Acquire) {
        return Ok(None);
    }
    result.map(Some)
}

pub(crate) fn download_cancel(db: &str, operation: &str) -> Result<(), String> {
    jobs::cancel_scoped(request_key("download", db, operation)?).map_err(|_| "font.busy".into())
}

pub(crate) fn download_request(
    db: &str,
    name: &str,
    variant: &str,
    operation: &str,
) -> Result<Option<ReaderFontInfo>, String> {
    let family = find(name, Some(variant))?;
    let Some(job) = start_request("download", db, operation)? else {
        return Ok(None);
    };
    let _slot = DOWNLOAD.try_lock().map_err(|_| "font.busy")?;
    let result = fetch(family, variant, None, Some(&job.0));
    let Some(bytes) = finish_request(job, result)? else {
        return Ok(None);
    };
    // Once publishing begins, a late Cancel must never orphan or delete a face.
    publish(db, name, variant, &bytes).map(Some)
}

fn publish(db: &str, name: &str, variant: &str, bytes: &[u8]) -> Result<ReaderFontInfo, String> {
    super::save_with(db, bytes, None, |info| {
        edit(db, |s| {
            s.downloads.retain(|d| {
                d.info.digest != info.digest && (d.family != name || d.variant != variant)
            });
            s.downloads.push(ReaderFontDownload {
                family: name.into(),
                variant: variant.into(),
                info: info.clone(),
            });
            Ok(())
        })
    })
}

pub(crate) fn preview(
    db: &str,
    name: &str,
    variant: &str,
    script: &str,
) -> Result<Vec<u8>, String> {
    preview_with_job(db, name, variant, script, None)
}

pub(crate) fn preview_cancel(db: &str, operation: &str) -> Result<(), String> {
    jobs::cancel_scoped(request_key("preview", db, operation)?).map_err(|_| "font.busy".into())
}

pub(crate) fn preview_request(
    db: &str,
    name: &str,
    variant: &str,
    script: &str,
    operation: &str,
) -> Result<Option<Vec<u8>>, String> {
    let Some(job) = start_request("preview", db, operation)? else {
        return Ok(None);
    };
    let result = preview_with_job(db, name, variant, script, Some(&job));
    finish_request(job, result)
}

fn preview_with_job(
    db: &str,
    name: &str,
    variant: &str,
    script: &str,
    job: Option<&Job>,
) -> Result<Vec<u8>, String> {
    let _slot = PREVIEW.try_lock().map_err(|_| "font.busy")?;
    let family = find(name, Some(variant))?;
    if let Some(job) = job {
        job.current()?;
    }
    let state = shelf(SqliteLibrary::open(db)?.connection())?;
    if let Some(job) = job {
        job.current()?;
    }
    let sample = specimen::sample(script, &family.scripts);
    let data = if let Some(row) = state
        .downloads
        .iter()
        .find(|d| d.family == name && d.variant == variant)
    {
        super::read(
            db,
            &row.info.digest,
            Some(&row.info.name),
            Some(row.info.size),
        )?
        .ok_or(INVALID)?
    } else {
        fetch(family, variant, Some(sample), job.map(|job| job.0.as_ref()))?
    };
    if let Some(job) = job {
        job.current()?;
    }
    specimen::render(&data, sample)
}
