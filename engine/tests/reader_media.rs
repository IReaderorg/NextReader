use nextreader_engine::api;
use nextreader_source_host::runtime::sha256_hex;
use std::fs;
use std::path::PathBuf;

const LORA: &[u8] = include_bytes!("../../app/assets/fonts/Lora.ttf");
const ROBOTO: &[u8] = include_bytes!("../../app/assets/fonts/roboto-regular.ttf");

fn library() -> (tempfile::TempDir, String, PathBuf) {
    let dir = tempfile::tempdir().expect("temporary library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let fonts = dir.path().join("reader-fonts-v1");
    (dir, db, fonts)
}

fn marked(digest: &str, bytes: &[u8]) -> Vec<u8> {
    let mut record = format!("NextReader font v1\n{digest}\n").into_bytes();
    record.extend_from_slice(bytes);
    record
}

#[test]
fn a_legacy_font_remains_readable_and_retries_after_an_interrupted_upgrade() {
    let (_root, db, folder) = library();
    fs::create_dir(&folder).expect("legacy store");
    let digest = sha256_hex(LORA);
    let path = folder.join(format!("{digest}.nrf"));
    fs::write(&path, LORA).expect("legacy file");
    let lock = fs::File::create(folder.join(".writer.lock")).expect("other writer");
    lock.try_lock().expect("lock");
    let read = || api::reader_font_read(db.clone(), digest.clone(), None, None);
    assert_eq!(read().expect("read while waiting").as_deref(), Some(LORA));
    assert_eq!(fs::read(&path).expect("original copy"), LORA);
    drop(lock);
    assert_eq!(read().expect("retry").as_deref(), Some(LORA));
    assert_eq!(fs::read(&path).expect("upgraded"), marked(&digest, LORA));
}

#[test]
fn enforce_storage_limits_before_publishing_a_new_record() {
    const QUOTA: u64 = 64 * 1024 * 1024;
    let (_root, db, folder) = library();
    fs::create_dir(&folder).expect("legacy store");
    let slot = |i: usize| folder.join(format!("{i:064x}.nrf"));
    // Unknown files with a matching record name still consume space.
    for i in 0..32 {
        fs::write(slot(i), [0]).expect("counting fixture");
    }
    let digest = sha256_hex(LORA);
    let expected = folder.join(format!("{digest}.nrf"));
    let save = || api::reader_font_save(db.clone(), LORA.to_vec(), None);
    assert_eq!(save().expect_err("file count"), "font.limit");
    assert!(!expected.exists());
    fs::remove_file(slot(31)).expect("make room");
    let bytes = marked(&digest, LORA).len() as u64;
    let other = fs::File::create(slot(0)).expect("existing file");
    other.set_len(QUOTA - 30 - bytes + 1).expect("over cap");
    assert_eq!(save().expect_err("byte quota"), "font.limit");
    assert!(!expected.exists());
    other.set_len(QUOTA - 30 - bytes).expect("exact cap");
    save().expect("exactly within quota");
    save().expect("repeat at quota");
    assert_eq!(fs::read(expected).expect("complete"), marked(&digest, LORA));
}

#[test]
fn old_server_uploads_upgrade_in_place_and_native_records_reopen() {
    let (_root, db, folder) = library();
    let digest = sha256_hex(LORA);
    let path = folder.join(format!("{digest}.nrf"));
    fs::create_dir(&folder).expect("old library");
    fs::write(&path, LORA).expect("legacy web font");
    let read = |name, size| api::reader_font_read(db.clone(), digest.clone(), name, size);
    assert_eq!(read(None, None).expect("legacy").as_deref(), Some(LORA));
    assert_eq!(fs::read(&path).expect("upgraded"), marked(&digest, LORA));
    let face =
        api::reader_font_save(db.clone(), LORA.to_vec(), Some(digest.clone())).expect("repeat");
    assert!(face.name.contains("Lora"));
    assert_eq!(face.size as usize, LORA.len());
    assert_eq!(face.digest, digest);
    assert_eq!(
        read(Some(face.name.clone()), Some(face.size))
            .expect("native")
            .as_deref(),
        Some(LORA)
    );
    assert!(read(Some("other".into()), Some(face.size)).is_err());
    assert!(read(Some(face.name), Some(face.size + 1)).is_err());
    api::reader_font_collect(db.clone(), vec![digest.clone()]).expect("keep");
    assert!(path.exists());
    api::reader_font_collect(db.clone(), vec![]).expect("remove");
    assert!(read(None, None).expect("absent").is_none());
}

#[test]
fn collection_keeps_corrupt_unknown_and_interrupted_files_and_repairs_only_owned_records() {
    let (_root, db, folder) = library();
    let digest = sha256_hex(LORA);
    let path = folder.join(format!("{digest}.nrf"));
    fs::create_dir(&folder).expect("old library");
    fs::write(&path, b"unrelated").expect("existing file");
    let save = || api::reader_font_save(db.clone(), LORA.to_vec(), None);
    assert!(save().is_err());
    assert_eq!(fs::read(&path).expect("intact"), b"unrelated");
    fs::write(&path, marked(&digest, b"broken")).expect("damaged");
    let other = folder.join("unrelated.nrf");
    let pending = folder.join(".pending-interrupted");
    fs::write(&other, b"leave this").expect("unknown");
    fs::write(&pending, b"unfinished").expect("pending");
    let disguised = b"not a font";
    let spoofed = folder.join(format!("{}.nrf", sha256_hex(disguised)));
    fs::write(&spoofed, disguised).expect("spoofed");
    assert!(api::reader_font_read(db.clone(), digest.clone(), None, None).is_err());
    api::reader_font_collect(db.clone(), vec![]).expect("bounded collection");
    assert_eq!(
        fs::read(&path).expect("damaged preserved"),
        marked(&digest, b"broken")
    );
    assert_eq!(
        fs::read(&other).expect("unrelated preserved"),
        b"leave this"
    );
    assert_eq!(
        fs::read(&pending).expect("interrupted preserved"),
        b"unfinished"
    );
    assert_eq!(fs::read(&spoofed).expect("spoofed preserved"), disguised);
    save().expect("approve original again");
    assert_eq!(fs::read(&path).expect("repaired"), marked(&digest, LORA));
}

#[test]
fn wrong_digests_and_traversal_cannot_reach_the_filesystem() {
    let (_root, db, folder) = library();
    for digest in [
        "../escape".to_owned(),
        "a".repeat(63),
        "A".repeat(64),
        "f".repeat(65),
    ] {
        assert!(api::reader_font_read(db.clone(), digest.clone(), None, None).is_err());
        assert!(api::reader_font_collect(db.clone(), vec![digest.clone()]).is_err());
        assert!(api::reader_font_save(db.clone(), LORA.to_vec(), Some(digest)).is_err());
    }
    assert!(api::reader_font_save(db.clone(), LORA.to_vec(), Some(sha256_hex(ROBOTO))).is_err());
    assert!(api::reader_font_save(db, vec![0; 32], None).is_err());
    assert!(!folder.exists());
}

#[test]
fn a_stale_cleanup_cannot_remove_the_current_selection_or_durable_user_data() {
    let (_root, db, folder) = library();
    let face = api::reader_font_save(db.clone(), ROBOTO.to_vec(), None).expect("new selection");
    let old = api::reader_font_save(db.clone(), LORA.to_vec(), None).expect("old selection");
    let active = folder.join(format!("{}.nrf", face.digest));
    let key = "flutter.readerFont.v1".to_owned();
    let value = serde_json::to_string(&face).expect("font preferences");
    api::kv_set(
        db.clone(),
        key.clone(),
        "String".into(),
        serde_json::to_string(&value).expect("stored string"),
    )
    .expect("selection");
    api::reader_font_collect(db.clone(), vec![old.digest]).expect("stale cleanup");
    assert!(active.exists());
    api::kv_remove(db.clone(), key).expect("confirmed removal");
    api::reader_font_collect(db, vec![]).expect("delete old copies");
    assert!(!active.exists());
}

#[test]
fn concurrent_saves_publish_only_one_complete_record() {
    let (_root, db, folder) = library();
    let start = std::sync::Barrier::new(5);
    std::thread::scope(|scope| {
        for _ in 0..5 {
            scope.spawn(|| {
                start.wait();
                api::reader_font_save(db.clone(), LORA.to_vec(), None).expect("concurrent save");
            });
        }
    });
    let digest = sha256_hex(LORA);
    assert_eq!(
        fs::read(folder.join(format!("{digest}.nrf"))).expect("complete"),
        marked(&digest, LORA)
    );
    assert!(
        fs::read_dir(folder)
            .expect("inspect")
            .flatten()
            .all(|x| !x.file_name().to_string_lossy().starts_with(".pending"))
    );
}

#[cfg(any(unix, windows))]
#[test]
fn redirected_font_dirs_and_files_stay_untouched() {
    #[cfg(unix)]
    use std::os::unix::fs::{symlink as symlink_file, symlink as symlink_dir};
    #[cfg(windows)]
    use std::os::windows::fs::{symlink_dir, symlink_file};
    let (root, db, folder) = library();
    let outside = root.path().join("separate");
    fs::create_dir(&outside).expect("fixture");
    let digest = sha256_hex(LORA);
    let name = format!("{digest}.nrf");
    let raw = outside.join(&name);
    fs::write(&raw, LORA).expect("original");
    let linked = symlink_dir(&outside, &folder);
    // Windows may disable link creation for an unprivileged test session.
    #[cfg(windows)]
    if linked
        .as_ref()
        .is_err_and(|e| e.raw_os_error() == Some(1314))
    {
        return;
    }
    linked.expect("link");
    let assert_denied = || {
        assert!(api::reader_font_read(db.clone(), digest.clone(), None, None).is_err());
        assert!(api::reader_font_save(db.clone(), LORA.to_vec(), None).is_err());
        let _ = api::reader_font_collect(db.clone(), vec![]);
        assert_eq!(fs::read(&raw).expect("outside preserved"), LORA);
    };
    assert_denied();
    #[cfg(unix)]
    fs::remove_file(&folder).expect("unlink");
    #[cfg(windows)]
    fs::remove_dir(&folder).expect("unlink");
    fs::create_dir(&folder).expect("local");
    symlink_file(&raw, folder.join(name)).expect("link file");
    assert_denied();
}

fn wave(size: u32) -> Vec<u8> {
    let mut data = vec![0; (size as usize).min(65544)];
    data[..4].copy_from_slice(b"RIFF");
    data[8..16].copy_from_slice(b"WAVEfmt ");
    data[36..40].copy_from_slice(b"data");
    for (at, value) in [
        (4, size - 8),
        (16, 16),
        (24, 44100),
        (28, 44100 * 4),
        (40, size - 44),
    ] {
        data[at..at + 4].copy_from_slice(&value.to_le_bytes());
    }
    for (at, value) in [(20, 1u16), (22, 2), (32, 4), (34, 16)] {
        data[at..at + 2].copy_from_slice(&value.to_le_bytes());
    }
    data
}

#[test]
fn waveform_checks_the_actual_payload_without_copying_megabytes_across_the_bridge() {
    const CAP: u32 = 6 * 1024 * 1024;
    let prefix = wave(CAP);
    api::validate_wave(prefix.clone(), CAP).expect("stereo PCM");
    api::validate_wave(wave(48), 48).expect("single frame");
    assert!(api::validate_wave(prefix[..65543].to_vec(), CAP).is_err());
    assert!(api::validate_wave(prefix.clone(), CAP - 4).is_err());
    assert!(api::validate_wave(wave(CAP + 4), CAP + 4).is_err());
    assert!(api::validate_wave(wave(44), 44).is_err());
    assert!(api::validate_wave(wave(47), 47).is_err());
    assert!(api::validate_wave(vec![], u32::MAX).is_err());
    for i in [0, 4, 8, 12, 16, 20, 22, 24, 28, 32, 34, 36, 40] {
        let mut invalid = prefix.clone();
        invalid[i] ^= 0x80;
        assert!(api::validate_wave(invalid, CAP).is_err(), "field at {i}");
    }
}
