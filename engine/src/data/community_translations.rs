//! Anonymous IReader Worker access. No session credentials or provider keys.
use super::{service_http, sqlite::SqliteLibrary, sync_config, translations};
use crate::domain::{
    community_translations::{
        CommunityChapter, CommunityTranslation, CommunityTranslationRequest, book_hash, compress,
        content_hash, decompress,
    },
    hex_digest,
    translations::{MAX_TEXT_BYTES, TranslationRecord, source_hash},
};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

const INVALID: &str = "community_translation:invalid";
const UNCONFIGURED: &str = "community_translation:unconfigured";
const CHANGED: &str = "community_translation:changed";
const EXISTS: &str = "community_translation:exists";
const DENIED: &str = "community_translation:denied";
const FAILED: &str = "community_translation:unavailable";
const PARTIAL: &str = "community_translation:partial";
const ENGINE: &str = "nextreader";
type Result<T> = std::result::Result<T, String>;

fn configuration(db: &str) -> Result<(i64, String)> {
    let profile = sync_config::connections(db, None).map_err(|_| UNCONFIGURED)?;
    let base = profile.community_proxy_url.trim_end_matches('/');
    if base.is_empty() || base.contains(['?', '#']) {
        return Err(UNCONFIGURED.into());
    }
    nextreader_source_host::policy::validate_public_https_url(&format!("{base}/v1/health"))
        .map_err(|_| UNCONFIGURED)?;
    Ok((profile.revision, base.to_owned()))
}

pub fn endpoint(db: &str) -> Result<String> {
    Ok(configuration(db)?.1)
}

pub fn health(db: &str, approved_endpoint: &str) -> Result<()> {
    let config = configuration(db)?;
    if config.1 != approved_endpoint {
        return Err(CHANGED.into());
    }
    let (status, data) = service_http::send_bytes(
        "GET",
        &format!("{approved_endpoint}/v1/health"),
        &[],
        None,
        4096,
    )
    .map_err(|_| FAILED)?;
    if configuration(db)? != config {
        return Err(CHANGED.into());
    }
    let response: Value = serde_json::from_slice(&data).map_err(|_| FAILED)?;
    if status != 200 || response["ok"] != true || response["service"] != "ireader-community-proxy" {
        return Err(FAILED.into());
    }
    Ok(())
}

struct PublicationSnapshot {
    view: CommunityChapter,
    original: String,
    occupied: bool,
}

fn classification(conn: &Connection, dir: &str, book: u32) -> Result<(bool, bool)> {
    let linked = conn
        .query_row(
            "SELECT source_id, genres_json FROM linked_books WHERE book_id=?1",
            [book],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    super::similar_titles::decode(r.get(1)?)?,
                ))
            },
        )
        .optional()
        .map_err(|_| FAILED)?;
    let Some((id, genres)) = linked else {
        return Ok((false, false));
    };
    if crate::domain::community_translations::mature_genres(&genres.unwrap_or_default()) {
        return Ok((true, false));
    }
    let source = super::wasm_sources::list_sources(dir)
        .ok()
        .and_then(|sources| sources.into_iter().find(|source| source.id == id));
    Ok(match source {
        Some(source) => (source.nsfw, false),
        None => (false, true),
    })
}

fn read_chapter(
    conn: &Connection,
    dir: &str,
    book: u32,
    index: u32,
    revision: i64,
    base: String,
) -> Result<PublicationSnapshot> {
    sync_config::check_revision_in(conn, revision).map_err(|_| CHANGED)?;
    let (mature, unclassified) = classification(conn, dir, book)?;
    let (digest, title, author, chapter, original): (Vec<u8>, String, String, String, String) =
        conn.query_row(
            "SELECT b.digest,b.title,b.author,c.title,c.body FROM books b
             JOIN chapters c ON c.book_id=b.id WHERE b.id=?1 AND c.ordinal=?2 AND c.available=1
             AND octet_length(b.digest)<=128 AND octet_length(b.title)<=2048
             AND octet_length(b.author)<=2048 AND octet_length(c.title)<=2048
             AND octet_length(c.body) BETWEEN 1 AND ?3",
            params![book, index, MAX_TEXT_BYTES as u32],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)),
        )
        .map_err(|_| CHANGED)?;
    if original.trim().is_empty() {
        return Err(INVALID.into());
    }
    let saved = translations::get_in(conn, book, index, false).map_err(|_| FAILED)?;
    let occupied = saved.is_some();
    let mut sha = Sha256::new();
    sha.update(
        serde_json::to_vec(&(
            book,
            index,
            digest,
            &title,
            &author,
            &chapter,
            revision,
            &base,
            mature,
            unclassified,
        ))
        .map_err(|_| FAILED)?,
    );
    sha.update(Sha256::digest(original.as_bytes()));
    let source_identity = hex_digest(&sha.clone().finalize());
    let mut saved_engine = String::new();
    let mut saved_job = String::new();
    if let Some(record) = &saved {
        // A manual edit, a backup import or a community copy has no eligible
        // foreground job. The replacement trigger invalidates attribution.
        if let Some((engine, job, foreground)) = conn
            .query_row(
                "SELECT engine_id,job_id,foreground FROM translation_attribution
             WHERE book_id=?1 AND ordinal=?2",
                params![book, index],
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, bool>(2)?,
                    ))
                },
            )
            .optional()
            .map_err(|_| FAILED)?
        {
            saved_engine = engine;
            if foreground {
                saved_job = job;
            }
            sha.update(serde_json::to_vec(&(&saved_engine, &saved_job)).map_err(|_| FAILED)?);
        }
        sha.update(
            serde_json::to_vec(&(
                &record.title,
                &record.source_lang,
                &record.target_lang,
                &record.source_hash,
                record.updated_at_ms,
            ))
            .map_err(|_| FAILED)?,
        );
        sha.update(record.text.as_bytes());
    }
    let identity = hex_digest(&sha.finalize());
    let saved = saved.filter(|entry| !entry.source_hash.is_empty() && entry.matches(&original));
    if saved.is_none() {
        saved_engine.clear();
        saved_job.clear();
    }
    Ok(PublicationSnapshot {
        view: CommunityChapter {
            revision,
            endpoint: base,
            identity,
            title,
            author,
            chapter,
            saved,
            source_identity,
            saved_engine,
            saved_job,
            mature,
            unclassified,
        },
        original,
        occupied,
    })
}

fn snapshot(db: &str, dir: &str, book: u32, index: u32) -> Result<PublicationSnapshot> {
    let (revision, base) = configuration(db)?;
    let mut lib = SqliteLibrary::open_existing(db).map_err(|_| FAILED)?;
    let tx = lib.connection().transaction().map_err(|_| FAILED)?;
    read_chapter(&tx, dir, book, index, revision, base)
}

pub fn prepare(db: &str, dir: &str, book_id: u32, chapter_index: u32) -> Result<CommunityChapter> {
    translations::migrate(db).map_err(|_| FAILED)?;
    Ok(snapshot(db, dir, book_id, chapter_index)?.view)
}

fn token(value: &str, max: usize) -> bool {
    !value.is_empty()
        && value.len() <= max
        && !value.contains("..")
        && value
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'_' | b'-' | b'.'))
}

fn valid_name(name: &str) -> bool {
    name.chars().count() <= 48 && !name.chars().any(char::is_control)
}

fn current(db: &str, dir: &str, req: &CommunityTranslationRequest) -> Result<PublicationSnapshot> {
    let chapter = snapshot(db, dir, req.book_id, req.chapter_index)?;
    if (chapter.view.mature || chapter.view.unclassified) && !req.allow_mature {
        return Err(DENIED.into());
    }
    if req.action == "shareSaved" {
        authorize_foreground(&chapter.view, req)?;
    }
    if chapter.view.revision != req.revision
        || chapter.view.endpoint != req.endpoint
        || chapter.view.identity != req.identity
    {
        return Err(CHANGED.into());
    }
    Ok(chapter)
}

fn authorize_foreground(
    chapter: &CommunityChapter,
    req: &CommunityTranslationRequest,
) -> Result<()> {
    if chapter.mature
        || chapter.unclassified
        || req.contributor_name.trim().is_empty()
        || req.allow_mature
        || chapter.saved_engine.is_empty()
    {
        return Err(DENIED.into());
    }
    if req.id.len() != 32
        || !req.id.bytes().all(|c| c.is_ascii_hexdigit())
        || req.id != chapter.saved_job
        || req.preview_hash != chapter.source_identity
        || chapter
            .saved
            .as_ref()
            .is_none_or(|entry| entry.target_lang != req.target_language)
    {
        return Err(CHANGED.into());
    }
    Ok(())
}

struct Client<'a> {
    db: &'a str,
    dir: &'a str,
    req: &'a CommunityTranslationRequest,
    chapter: CommunityChapter,
    book: String,
    hash: String,
    local_hash: String,
}

pub fn run(
    db: &str,
    dir: &str,
    request: CommunityTranslationRequest,
) -> Result<Vec<CommunityTranslation>> {
    let req = &request;
    if !req.approved {
        return Err(DENIED.into());
    }
    if !token(&req.target_language, 32)
        || !(0.0..=5.0).contains(&req.minimum_rating)
        || !valid_name(&req.contributor_name)
    {
        return Err(INVALID.into());
    }
    let chapter = current(db, dir, req)?;
    let client = Client {
        db,
        dir,
        req,
        book: book_hash(&chapter.view.title, &chapter.view.author),
        hash: content_hash(&chapter.original),
        local_hash: source_hash(&chapter.original),
        chapter: chapter.view,
    };
    match req.action.as_str() {
        "lookup" => Ok(client.lookup()?.into_iter().map(|row| row.info).collect()),
        "share" | "shareSaved" => Ok(vec![client.share()?]),
        "download" | "save" if token(&req.id, 80) => {
            if req.action == "save" && chapter.occupied {
                return Err(EXISTS.into());
            }
            Ok(vec![client.download()?])
        }
        _ => Err(INVALID.into()),
    }
}

struct Row {
    info: CommunityTranslation,
    key: String,
    size: usize,
    compressed: usize,
}

#[cfg(test)]
mod wire_tests;

// IReader's engine ID is a lowercase display name. The Worker accepts
// spaces but no parentheses after decoding the R2 path. Keep the full
// edition in D1 and omit only the two punctuation marks in the file name.
fn engine_stem(engine: &str) -> Option<String> {
    if engine.len() > 80
        || engine.trim() != engine
        || engine.contains("..")
        || !engine.bytes().any(|b| b.is_ascii_alphanumeric())
        || !engine
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._- ()".contains(&b))
    {
        return None;
    }
    Some(engine.replace(['(', ')'], ""))
}

fn object_route(key: &str, book: &str, lang: &str, engine: &str) -> Option<String> {
    if key.len() > 512
        || key.contains("..")
        || !token(book, 32)
        || !token(lang, 32)
        || lang == "."
        || book == "."
    {
        return None;
    }
    let stem = engine_stem(engine)?;
    let file = key
        .strip_prefix(&format!("translations/{book}/{lang}/"))?
        .strip_suffix(".bin")?;
    let (chapter, suffix) = file.rsplit_once(&format!("_{stem}_"))?;
    if !token(chapter, 32)
        || chapter == "."
        || suffix.len() != 8
        || !suffix.bytes().all(|c| c.is_ascii_hexdigit())
    {
        return None;
    }
    // Every component above is a single safe segment. Never accept a
    // caller-supplied escape or decode a key received from D1.
    Some(format!("object/{}", key.replace(' ', "%20")))
}

fn hash_route(hash: &str, lang: &str, engine: &str) -> String {
    let query = url::form_urlencoded::Serializer::new(String::new())
        .append_pair("contentHash", hash)
        .append_pair("targetLanguage", lang)
        .append_pair("engineId", engine)
        .finish();
    format!("hash?{query}")
}

fn unique_rows(rows: &[Value], limit: usize) -> Result<()> {
    if rows.len() > limit {
        return Err(INVALID.into());
    }
    let mut ids = std::collections::HashSet::new();
    let mut keys = std::collections::HashSet::new();
    for row in rows {
        if row["id"].as_str().is_some_and(|id| !ids.insert(id))
            || row["r2_object_key"]
                .as_str()
                .is_some_and(|key| !keys.insert(key))
        {
            return Err(INVALID.into());
        }
    }
    Ok(())
}

impl Client<'_> {
    fn send(
        &self,
        method: &str,
        path: &str,
        body: Option<Vec<u8>>,
        limit: usize,
    ) -> Result<(u16, Vec<u8>)> {
        let mime = if method == "PUT" {
            "application/octet-stream"
        } else {
            "application/json"
        };
        let url = format!("{}/v1/translations/{path}", self.req.endpoint);
        current(self.db, self.dir, self.req)?;
        let response = service_http::send_bytes_timeout(
            method,
            &url,
            &[("Content-Type", mime)],
            body,
            limit,
            Duration::from_secs(25),
        );
        current(self.db, self.dir, self.req)?;
        match response {
            Ok((401 | 403, _)) => Err(DENIED.into()),
            Ok(data) => Ok(data),
            Err(_) => Err(FAILED.into()),
        }
    }

    fn query(&self, path: &str) -> Result<Value> {
        let (status, data) = self.send("GET", path, None, 1024 * 1024)?;
        if status != 200 {
            return Err(FAILED.into());
        }
        serde_json::from_slice(&data).map_err(|_| INVALID.into())
    }

    fn lookup(&self) -> Result<Vec<Row>> {
        let response = self.query(&format!(
            "book?bookHash={}&targetLanguage={}",
            self.book, self.req.target_language,
        ))?;
        let rows = response["results"].as_array().ok_or(INVALID)?;
        unique_rows(rows, 200)?;
        let mut matches = Vec::new();
        for value in rows {
            if value["book_hash"] != self.book
                || value["content_hash"] != self.hash
                || value["book_title"] != self.chapter.title
                || value["book_author"] != self.chapter.author
                || value["chapter_name"] != self.chapter.chapter
                || value["target_language"] != self.req.target_language
            {
                continue;
            }
            if let Some(row) = self.parse(value) {
                matches.push(row);
            }
        }
        Ok(matches)
    }

    fn parse(&self, value: &Value) -> Option<Row> {
        let id = value["id"].as_str()?;
        let engine = value["engine_id"].as_str()?;
        let source = value["source_language"].as_str()?;
        let name = value["contributor_name"].as_str().unwrap_or_default();
        let rating = value["rating"].as_f64().unwrap_or_default();
        let key = value["r2_object_key"].as_str()?;
        let size = usize::try_from(value["original_size"].as_u64()?).ok()?;
        let compressed = usize::try_from(value["compressed_size"].as_u64()?).ok()?;
        object_route(key, &self.book, &self.req.target_language, engine)?;
        if !token(id, 80)
            || id == "."
            || !token(source, 32)
            || !valid_name(name)
            || !(self.req.minimum_rating..=5.0).contains(&rating)
            || !(1..=MAX_TEXT_BYTES).contains(&size)
            || !(1..=MAX_TEXT_BYTES).contains(&compressed)
        {
            return None;
        }
        Some(Row {
            key: key.to_owned(),
            size,
            compressed,
            info: CommunityTranslation {
                id: id.to_owned(),
                engine_id: engine.to_owned(),
                source_language: source.to_owned(),
                target_language: self.req.target_language.clone(),
                text: String::new(),
                rating,
                contributor_name: name.to_owned(),
                preview_hash: String::new(),
                download_count: u32::try_from(value["download_count"].as_u64().unwrap_or_default())
                    .ok()?,
            },
        })
    }

    fn download(&self) -> Result<CommunityTranslation> {
        let mut row = self
            .lookup()?
            .into_iter()
            .find(|r| r.info.id == self.req.id)
            .ok_or(CHANGED)?;
        let route = object_route(
            &row.key,
            &self.book,
            &row.info.target_language,
            &row.info.engine_id,
        )
        .ok_or(INVALID)?;
        let (status, bytes) = self.send("GET", &route, None, row.compressed)?;
        if status != 200 || bytes.len() != row.compressed {
            return Err(INVALID.into());
        }
        row.info.text = decompress(&bytes, row.size)?;
        let info = &row.info;
        let mut sha = Sha256::new();
        sha.update(
            serde_json::to_vec(&(
                &self.req.identity,
                &row.key,
                &info.id,
                &info.source_language,
                &info.target_language,
                &info.engine_id,
                &info.contributor_name,
            ))
            .map_err(|_| INVALID)?,
        );
        sha.update(info.text.as_bytes());
        let digest = hex_digest(&sha.finalize());
        if self.req.action == "save" {
            if self.req.preview_hash != digest {
                return Err(CHANGED.into());
            }
            self.save(info)?;
            row.info.text.clear();
        } else {
            // Download count is advisory. Never retry a failed increment.
            if let Ok((200, _)) = self.send("POST", &format!("{}/download", info.id), None, 4096) {
                row.info.download_count = row.info.download_count.saturating_add(1);
            }
            current(self.db, self.dir, self.req)?;
            row.info.preview_hash = digest;
        }
        Ok(row.info)
    }

    fn save(&self, info: &CommunityTranslation) -> Result<()> {
        let req = self.req;
        let entry = TranslationRecord {
            book_id: req.book_id,
            chapter_index: req.chapter_index,
            title: self.chapter.chapter.clone(),
            source_lang: info.source_language.clone(),
            target_lang: info.target_language.clone(),
            text: info.text.clone(),
            source_hash: self.local_hash.clone(),
            updated_at_ms: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_err(|_| FAILED)?
                .as_millis()
                .try_into()
                .map_err(|_| FAILED)?,
        };
        entry.validate().map_err(|_| INVALID)?;
        let mut lib = SqliteLibrary::open_existing(self.db).map_err(|_| FAILED)?;
        let tx = lib
            .connection()
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(|_| FAILED)?;
        let chapter = read_chapter(
            &tx,
            self.dir,
            req.book_id,
            req.chapter_index,
            req.revision,
            req.endpoint.clone(),
        )?;
        if chapter.occupied {
            return Err(EXISTS.into());
        }
        if chapter.view.identity != req.identity {
            return Err(CHANGED.into());
        }
        // The immediate transaction holds the writer lock from the absence check.
        if !translations::store(&tx, &entry, false).map_err(|_| FAILED)? {
            return Err(EXISTS.into());
        }
        tx.commit().map_err(|_| FAILED.into())
    }

    fn share(&self) -> Result<CommunityTranslation> {
        let entry = self.chapter.saved.as_ref().ok_or(CHANGED)?;
        if entry.target_lang != self.req.target_language || !token(&entry.source_lang, 32) {
            return Err(INVALID.into());
        }
        let bytes = compress(&entry.text)?;
        let lang = &entry.target_lang;
        // The Worker upserts by ID. Never reuse an ID from a caller or another
        // contributor. Match IReader's independent UUIDs for metadata and R2.
        let id = uuid()?;
        let suffix = uuid()?;
        // The local ordinal is not a source chapter number.
        let engine = match self.chapter.saved_engine.as_str() {
            "" | "unknown" | "nextreader unknown" => ENGINE,
            name => name,
        };
        let stem = engine_stem(engine).ok_or(INVALID)?;
        let key = format!(
            "translations/{}/{lang}/unknown_{stem}_{}.bin",
            self.book,
            &suffix[..8]
        );
        let object = object_route(&key, &self.book, lang, engine).ok_or(INVALID)?;
        let existing = self.query(&hash_route(&self.hash, lang, engine))?;
        if !existing.get("result").is_some_and(Value::is_null) {
            return Err(EXISTS.into());
        }
        let listed = self.query(&format!(
            "book?bookHash={}&chapterNumber=-1&targetLanguage={lang}",
            self.book
        ))?;
        let rows = listed["results"].as_array().ok_or(INVALID)?;
        unique_rows(rows, 50)?;
        if rows.len() >= 50
            || rows.iter().any(|r| {
                r["id"] == id
                    || r["r2_object_key"] == key
                    || (r["content_hash"] == self.hash && r["engine_id"] == engine)
            })
        {
            return Err(EXISTS.into());
        }
        let metadata = json!({
            "id": id, "contentHash": self.hash, "bookHash": self.book,
            "bookTitle": self.chapter.title, "bookAuthor": self.chapter.author, "bookCover": "",
            "chapterName": self.chapter.chapter, "chapterNumber": -1,
            "sourceLanguage": entry.source_lang, "targetLanguage": lang, "engineId": engine,
            "r2ObjectKey": key, "originalSize": entry.text.len(), "compressedSize": bytes.len(),
            "compressionRatio": bytes.len() as f64 / entry.text.len() as f64,
            "contributorId": "", "contributorName": self.req.contributor_name,
            "rating": 0, "ratingCount": 0, "downloadCount": 0,
        });
        let payload = serde_json::to_vec(&metadata).map_err(|_| INVALID)?;
        // This Worker has no conditional PUT. Require its exact missing-object
        // response, and do not retry an uncertain write or delete an orphan.
        let (status, data) = self.send("GET", &object, None, MAX_TEXT_BYTES)?;
        if status != 404
            || serde_json::from_slice::<Value>(&data).map_err(|_| INVALID)?["error"] != "Not found"
        {
            return Err(EXISTS.into());
        }
        let (status, data) = self
            .send("PUT", &object, Some(bytes), 4096)
            .map_err(|error| if error == DENIED { DENIED } else { PARTIAL })?;
        let ack: Value = serde_json::from_slice(&data).map_err(|_| PARTIAL)?;
        if status != 201 || ack["ok"] != true || ack["objectKey"] != key {
            return Err(PARTIAL.into());
        }
        let (status, data) = self
            .send("POST", "metadata", Some(payload), 4096)
            .map_err(|_| PARTIAL)?;
        if status != 201
            || serde_json::from_slice::<Value>(&data).map_err(|_| PARTIAL)?["ok"] != true
        {
            return Err(PARTIAL.into());
        }
        Ok(CommunityTranslation {
            id,
            engine_id: engine.into(),
            source_language: entry.source_lang.clone(),
            target_language: lang.clone(),
            text: String::new(),
            rating: 0.0,
            contributor_name: self.req.contributor_name.clone(),
            download_count: 0,
            preview_hash: String::new(),
        })
    }
}

fn uuid() -> Result<String> {
    let mut bytes = [0u8; 16];
    getrandom::fill(&mut bytes).map_err(|_| FAILED)?;
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    let hex = format!("{:032x}", u128::from_be_bytes(bytes));
    Ok(format!(
        "{}-{}-{}-{}-{}",
        &hex[..8],
        &hex[8..12],
        &hex[12..16],
        &hex[16..20],
        &hex[20..]
    ))
}
