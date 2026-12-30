use super::*;
use omnira_source_host::http::RawHttpResponse;
use serde_json::{Value, json};
use std::io::Cursor;
use std::sync::atomic::{AtomicUsize, Ordering};

const ID: &str = "org.omnira.en.freewebnovel";
// Existing test transport convention. A public numeric address avoids DNS.
// Every call has an injected transport. No request goes to the network.
const INDEX: &str = "https://8.8.8.8/index.json";
const ICON: &str = "https://8.8.8.8/artwork.png";

fn png(w: u32, h: u32) -> Vec<u8> {
    let image = image::DynamicImage::new_rgb8(w, h);
    let mut encoded = Cursor::new(Vec::new());
    image
        .write_to(&mut encoded, image::ImageFormat::Png)
        .expect("PNG");
    encoded.into_inner()
}

fn index() -> Value {
    json!({"repo_version":1,"sources":[{
        "id":ID,"name":"FreeWebNovel","version":1,"abi":1,"lang":"en","origins":["https://books.example.test"],
        "sha256":"a".repeat(64),"wasm_url":"https://8.8.8.8/source.wasm","icon_url":ICON
    }]})
}

#[test]
fn index_type_labels_stay_with_each_validated_row_and_never_extend_grants() {
    let mut data = index();
    let old = data["sources"][0].clone();
    let mut screen = old.clone();
    screen["id"] = json!("z.screen");
    screen["sha256"] = json!("b".repeat(64));
    screen["wasm_url"] = json!("https://8.8.8.8/screen.wasm");
    screen["supportedTypes"] = json!(["movie", "serial", "series", "anime", "audio"]);
    let mut pages = old.clone();
    pages["id"] = json!("a.pages");
    pages["sha256"] = json!("c".repeat(64));
    pages["wasm_url"] = json!("https://8.8.8.8/pages.wasm");
    pages["cover_origins"] = json!(["https://covers.example.test"]);
    pages["supported_types"] = json!(["manhwa", "manga", "manhua"]);
    // Non-alphabetic input and an untagged middle row expose misalignment
    // between the validated repository rows and the optional declarations.
    data["sources"] = json!([screen, old, pages]);
    let raw = serde_json::to_vec(&data).expect("catalog");
    let (parsed, _) = parse_repository_with_icons(&raw, INDEX).expect("offline index");
    let mapped = super::super::map_index(parsed, &raw).expect("catalog metadata");
    assert_eq!(mapped.sources.len(), 3);
    for (row, (id, types)) in mapped.sources.iter().zip([
        ("z.screen", &["movie", "series", "anime", "audio"][..]),
        (ID, &["novel"][..]),
        ("a.pages", &["manhwa", "manga", "manhua"][..]),
    ]) {
        assert_eq!(row.id, id);
        assert_eq!(row.supported_types.as_deref().expect("labels"), types);
        assert_eq!(row.origins, ["https://books.example.test"]);
    }
    assert!(mapped.sources[0].cover_origins.is_empty());
    assert!(mapped.sources[1].cover_origins.is_empty());
    assert_eq!(
        mapped.sources[2].cover_origins,
        ["https://covers.example.test"]
    );
}

fn install_row() -> InstalledWasmSource {
    InstalledWasmSource {
        id: ID.into(),
        name: "FreeWebNovel".into(),
        lang: "en".into(),
        abi: 1,
        version: 1,
        nsfw: false,
        enabled: true,
        sha256: "a".repeat(64),
        approved_origins: vec!["https://books.example.test".into()],
        cover_origins: Vec::new(),
        repository_url: Some(INDEX.into()),
        wasm_filename: format!("{ID}-aaaaaaaaaaaa.wasm"),
        description: String::new(),
    }
}

fn reviewed(dir: &str, data: &Value) {
    review(
        dir,
        INDEX,
        || Ok(vec![data.to_string().into_bytes()]),
        || Ok(()),
    )
    .expect("index");
}

struct Transport<'a>(&'a (dyn Fn() -> (u16, Vec<u8>) + Sync));
impl HttpTransport for Transport<'_> {
    fn send_once(
        &self,
        url: &url::Url,
        method: &str,
        headers: &[(String, String)],
        body: Option<&[u8]>,
        timeout: Duration,
        max_bytes: usize,
    ) -> Result<RawHttpResponse, String> {
        assert_eq!(url.as_str(), ICON);
        assert_eq!(method, "GET");
        assert_eq!(
            headers,
            &[
                ("Accept".to_string(), "image/png".to_string()),
                ("Accept-Encoding".into(), "identity".into())
            ]
        );
        assert!(body.is_none());
        assert!(timeout <= Duration::from_secs(8));
        assert!(max_bytes <= 128 * 1024);
        let (status, body) = (self.0)();
        Ok(RawHttpResponse {
            status,
            body,
            headers: vec![("location".into(), "https://other.example.test/next".into())],
        })
    }
}

fn load(dir: &str, transport: &Transport<'_>) -> Option<Prepared> {
    prepare(dir, INDEX, ID, &"a".repeat(64), ICON, transport)
}

#[test]
fn only_the_current_review_can_request_the_matching_art_for_its_profile() {
    let a = tempfile::tempdir().expect("profile");
    let b = tempfile::tempdir().expect("profile");
    let dir = a.path().to_str().expect("path");
    let other = b.path().to_str().expect("path");
    let never = Transport(&|| panic!("unreviewed icon"));
    assert!(load(dir, &never).is_none());
    reviewed(dir, &index());
    assert!(
        review(
            dir,
            INDEX,
            || Ok(vec![b"{".to_vec()]),
            || panic!("invalid metadata cannot publish"),
        )
        .is_err()
    );
    load(dir, &Transport(&|| (200, png(16, 16)))).expect("prior review survives");
    reviewed(dir, &index());
    assert!(load(other, &never).is_none());
    assert!(prepare(dir, INDEX, ID, &"b".repeat(64), ICON, &never).is_none());
    assert!(
        prepare(
            dir,
            INDEX,
            ID,
            &"a".repeat(64),
            "https://8.8.8.8/changed.png",
            &never
        )
        .is_none()
    );
    assert!(
        load(
            dir,
            &Transport(&|| {
                revoke(dir, INDEX);
                (200, png(16, 16))
            })
        )
        .is_none()
    );
    assert!(load(dir, &never).is_none());
    let result = review(
        dir,
        INDEX,
        || {
            let mut next = index();
            next["sources"][0]["icon_url"] = Value::Null;
            reviewed(dir, &next);
            Ok(vec![index().to_string().into_bytes()])
        },
        || panic!("a superseded review must not publish"),
    );
    assert!(result.is_err());
    assert!(load(dir, &never).is_none());
}

#[test]
#[ignore = "requires the two packaged sources and original separate PNG in OMNIRA_TEST_REPO"]
fn packaged_artwork_reopens_and_tracks_the_installed_module() {
    use crate::data::wasm_sources::{host, set_source_enabled, uninstall_source};
    use omnira_source_host::repository::{WasmVerification, read_module};
    let (id, version) = match std::env::var("OMNIRA_TEST_RELEASE").as_deref() {
        Err(std::env::VarError::NotPresent) => (ID, 1),
        Ok("2" | "previous") => (ID, 2),
        Ok("current" | "previous-to-current") => (ID, 3),
        Ok("historical-1") => ("org.nextreader.en.freewebnovel", 1),
        Ok("historical-2") => ("org.nextreader.en.freewebnovel", 2),
        _ => panic!(
            "expected OMNIRA_TEST_RELEASE unset, 2, previous, current, previous-to-current, historical-1 or historical-2"
        ),
    };
    let root =
        PathBuf::from(std::env::var_os("OMNIRA_TEST_REPO").expect("private package directory"));
    let profile = tempfile::tempdir().expect("profile");
    let dir = profile.path().to_str().expect("directory");
    let mut index: Value =
        serde_json::from_slice(&fs::read(root.join("index.json")).expect("index")).expect("json");
    let rows = index["sources"].as_array_mut().expect("sources");
    let entry = rows
        .iter_mut()
        .find(|row| row["id"] == id)
        .expect("existing source");
    assert_eq!(entry["version"], version);
    assert_eq!(entry["abi"], 1);
    assert!(
        entry["icon_url"]
            .as_str()
            .is_some_and(|url| url.ends_with(&format!("/{id}.png")))
    );
    assert!(entry["icon_sha256"].is_string() && entry["icon_size"].is_number());
    // Use the private transport, retaining the actual published paths' content pins.
    entry["icon_url"] = json!(ICON);
    let parsed = review(
        dir,
        INDEX,
        || Ok(vec![index.to_string().into_bytes()]),
        || Ok(()),
    )
    .expect("profile review");
    let row = parsed
        .sources
        .iter()
        .find(|s| s.id == id)
        .expect("reviewed");
    let bytes = fs::read(root.join("icons").join(format!("{id}.png"))).expect("artwork");
    let wasm = read_module(&root.join("wasm").join(format!("{id}.wasm"))).expect("module");
    let art = prepare(
        dir,
        INDEX,
        id,
        &row.sha256,
        ICON,
        &Transport(&|| (200, bytes.clone())),
    )
    .expect("pinned PNG");
    let preview = repository_icon(dir, INDEX, id, &row.sha256, ICON)
        .expect("cached preview")
        .expect("visible");
    assert_eq!(preview, art.art.thumbnail);
    let installed = SourceInstaller::new(dir)
        .install_wasm_verified(
            host(),
            &wasm,
            Some(WasmVerification::Repository {
                source_id: &row.id,
                sha256: &row.sha256,
                version: row.version,
                abi: row.abi,
                nsfw: row.nsfw,
                lang: &row.lang,
            }),
            row.origins.clone(),
            row.cover_origins.clone(),
            Some(INDEX.to_string()),
        )
        .expect("verified install");
    assert_eq!(installed.id, id);
    assert_eq!(installed.version, row.version);
    replace(dir, &installed, Some(art));
    revoke(dir, INDEX);
    let load = || source_icon(dir, id, &row.sha256).expect("offline read");
    assert_eq!(load().as_ref(), Some(&preview));
    assert!(
        source_icon(dir, id, &"0".repeat(64))
            .expect("old row")
            .is_none()
    );
    set_source_enabled(dir, id, false).expect("disable");
    assert!(load().is_none());
    set_source_enabled(dir, id, true).expect("enable");
    assert_eq!(load().as_ref(), Some(&preview));
    uninstall_source(dir, id).expect("remove");
    assert!(load().is_none());
    assert!(!cache_path(dir, id, false).expect("art directory").exists());
}

#[test]
fn verified_install_can_save_an_unseen_icon_then_reopen_without_transport() {
    let profile = tempfile::tempdir().expect("profile");
    let dir = profile.path().to_str().expect("path");
    let mut row = install_row();
    let data = png(192, 192);
    let mut pinned = index();
    pinned["sources"][0]["icon_sha256"] = json!(sha256_hex(&data));
    pinned["sources"][0]["icon_size"] = json!(data.len());
    reviewed(dir, &pinned);
    assert!(cached(dir, &row).is_none());
    let first = load(dir, &Transport(&|| (200, data.clone()))).expect("verified PNG");
    let expected = first.art.thumbnail.clone();
    assert_ne!(expected, data, "UI receives a new encoding");
    replace(dir, &row, Some(first));
    revoke(dir, INDEX);
    assert_eq!(cached(dir, &row).map(|p| p.0), Some(expected));
    row.enabled = false;
    assert!(cached(dir, &row).is_none());
    row.enabled = true;
    row.sha256 = "b".repeat(64);
    assert!(cached(dir, &row).is_none());
    row.sha256 = "a".repeat(64);
    row.repository_url = None;
    assert!(cached(dir, &row).is_none());
    row.repository_url = Some(INDEX.into());
    let path = cache_path(dir, ID, false).expect("existing file");
    let mut edited = std::fs::read(&path).expect("cache");
    edited[0] ^= 1;
    std::fs::write(&path, edited).expect("corrupt only private artwork");
    assert!(cached(dir, &row).is_none());
    replace(dir, &row, None);
    assert!(!path.exists());
}

#[test]
fn old_unpinned_art_is_bounded_and_newer_pins_never_fall_back_to_unverified_bytes() {
    let profile = tempfile::tempdir().expect("profile");
    let dir = profile.path().to_str().expect("path");
    let data = png(16, 16);
    reviewed(dir, &index());
    let unpinned = load(dir, &Transport(&|| (200, data.clone()))).expect("legacy");
    assert!(load(dir, &Transport(&|| panic!("repeat download"))).is_some());
    for (field, wrong) in [
        ("icon_sha256", json!("b".repeat(64))),
        ("icon_size", json!(data.len() + 1)),
    ] {
        let mut row = index();
        row["sources"][0][field] = wrong;
        reviewed(dir, &row);
        assert!(load(dir, &Transport(&|| (200, data.clone()))).is_none());
    }
    let installed = install_row();
    replace(dir, &installed, Some(unpinned));
    assert!(cached(dir, &installed).is_none());
    let mut truncated = data.clone();
    truncated.truncate(truncated.len() - 4);
    for invalid in [
        Vec::new(),
        truncated,
        vec![42; 128 * 1024 + 1],
        b"<svg/>".to_vec(),
        png(257, 1),
    ] {
        reviewed(dir, &index());
        assert!(load(dir, &Transport(&|| (200, invalid.clone()))).is_none());
    }
    let count = AtomicUsize::new(0);
    reviewed(dir, &index());
    assert!(
        load(
            dir,
            &Transport(&|| {
                count.fetch_add(1, Ordering::Relaxed);
                (302, data.clone())
            })
        )
        .is_none()
    );
    assert_eq!(count.load(Ordering::Relaxed), 1);
}

#[test]
fn the_same_module_can_replace_its_artwork_without_authorizing_a_late_result() {
    let profile = tempfile::tempdir().expect("profile");
    let other = tempfile::tempdir().expect("profile");
    let dir = profile.path().to_str().expect("path");
    let second = other.path().to_str().expect("path");
    let installed = install_row();
    reviewed(dir, &index());
    replace(
        dir,
        &installed,
        load(dir, &Transport(&|| (200, png(16, 16)))),
    );
    let (_, previous) = cached(dir, &installed).expect("first icon");
    assert!(matches_revision(dir, ID, &previous));
    let original = cache_path(dir, ID, false).expect("first path");
    let copy = cache_path(second, ID, true).expect("other profile");
    std::fs::copy(original, copy).expect("copied optional cache");
    assert!(cached(second, &installed).is_none());
    reviewed(dir, &index());
    replace(
        dir,
        &installed,
        load(dir, &Transport(&|| (200, png(32, 32)))),
    );
    assert!(!matches_revision(dir, ID, &previous));
    let (_, current) = cached(dir, &installed).expect("new icon");
    assert!(matches_revision(dir, ID, &current));
    remove(dir, ID);
    assert!(!matches_revision(dir, ID, &current));
}

#[test]
fn no_artwork_short_circuits_offline_even_without_a_registry() {
    let profile = tempfile::tempdir().expect("profile");
    let dir = profile.path().to_str().expect("path");
    let missing = || source_icon(dir, ID, &"a".repeat(64)).expect("optional icon");
    assert_eq!(missing(), None);
    assert_eq!(
        std::fs::read_dir(profile.path()).expect("profile").count(),
        0
    );
    std::fs::create_dir(profile.path().join("source-icons-v1")).expect("empty icon cache");
    assert_eq!(missing(), None);
}

#[test]
fn separate_profiles_do_not_evict_each_others_active_reviews() {
    let profiles: Vec<_> = (0..5)
        .map(|_| tempfile::tempdir().expect("profile"))
        .collect();
    for profile in &profiles {
        let dir = profile.path().to_str().expect("path");
        reviewed(dir, &index());
    }
    let first = profiles[0].path().to_str().expect("path");
    assert!(load(first, &Transport(&|| (200, png(16, 16)))).is_some());
    for profile in &profiles {
        clear_reviews(profile.path().to_str().expect("path"));
    }
}
