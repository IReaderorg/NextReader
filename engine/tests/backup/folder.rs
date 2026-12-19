use super::{api, export, fixture, restore, seed};
use nextreader_engine::data::backup::{export_to_folder, write_to_folder};
use std::fs;
use std::path::{MAIN_SEPARATOR, Path};

const NAME: &str = "NextReader-2026-12-19T040512345678.nrb";

fn grant(root: &Path) -> String {
    let dir = root.join("backups");
    fs::create_dir(&dir).expect("folder");
    dir.canonicalize().expect("grant").display().to_string()
}

fn count(root: impl AsRef<Path>) -> usize {
    fs::read_dir(root).expect("list").count()
}

#[test]
fn desktop_publishes_one_restorable_snapshot_and_keeps_existing_files() {
    let (tmp, db, _, target) = fixture();
    let dir = grant(tmp.path());
    seed(&db, "The tide returns. 海");
    let path = Path::new(&dir).join(NAME);
    assert_eq!(export_to_folder(&db, &dir, NAME, false), Ok(None));
    let bytes = fs::read(&path).expect("saved archive");
    assert_eq!(bytes, export(&db).expect("portable format"));

    let archive = path.to_str().expect("path");
    assert_eq!(restore(&target, archive, false).expect("preview").added, 1);
    assert!(!Path::new(&target).exists());
    restore(&target, archive, true).expect("restore");
    let book = api::list_books(target.clone()).expect("restored").remove(0);
    assert_eq!(
        api::read_chapter(target, book.id, 1).expect("body").text,
        "The tide returns. 海"
    );

    assert_eq!(
        export_to_folder(&db, &dir, NAME, false),
        Err("backup.exists".into())
    );
    assert_eq!(
        write_to_folder(&dir, NAME, b"later"),
        Err("backup.exists".into())
    );
    assert_eq!(fs::read(path).expect("original"), bytes);
    assert_eq!(count(&dir), 1);
}

#[test]
fn android_leaves_only_complete_private_files_with_saf_compatible_basenames() {
    let (tmp, db, _, _) = fixture();
    let cache = grant(tmp.path());
    seed(&db, "Body");
    for _ in 0..2 {
        let stage = export_to_folder(&db, &cache, NAME, true)
            .expect("export")
            .expect("staging basename");
        let nonce = stage
            .strip_prefix(".nextreader-")
            .and_then(|s| s.strip_suffix(".tmp"))
            .expect("staging format");
        assert_eq!(nonce.len(), 32);
        assert!(
            nonce
                .bytes()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        );
        let path = Path::new(&cache).join(stage);
        assert_eq!(
            fs::read(&path).expect("staged"),
            export(&db).expect("archive")
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(path).expect("metadata").permissions().mode() & 0o077,
                0
            );
        }
    }
    assert_eq!(count(&cache), 2);
}

#[test]
fn invalid_names_do_not_export_or_accept_legacy_uploads() {
    let (tmp, db, _, _) = fixture();
    let dir = grant(tmp.path());
    for name in [
        "../NextReader-2026-12-19T040512.nrb",
        r"..\NextReader-2026-12-19T040512.nrb",
        "NextReader-2026-12-19T040.nrb",
        "NextReader-2026-12-19T040512:00.nrb",
        "NextReader-2026-12-19T040512.nrb.bak",
        "NextReader-2026-12-19T040512.nrb\n",
        "NextReader-123456789012345678901234567890123.nrb",
    ] {
        assert_eq!(
            export_to_folder(&db, &dir, name, true),
            Err("backup.name".into())
        );
        assert_eq!(
            write_to_folder(&dir, name, b"old client"),
            Err("backup.name".into())
        );
    }
    assert_eq!(write_to_folder(&dir, NAME, &[]), Err("backup.size".into()));
    assert!(!Path::new(&db).exists());
    assert_eq!(count(&dir), 0);
}

#[test]
fn a_grant_must_still_name_the_same_absolute_canonical_directory() {
    let (tmp, db, _, _) = fixture();
    let dir = grant(tmp.path());
    let sep = MAIN_SEPARATOR;
    let file = Path::new(&dir).join("file");
    fs::write(&file, b"unrelated").expect("fixture");
    for invalid in [
        String::new(),
        "backups".into(),
        format!("{dir}{sep}..{sep}backups"),
        format!("{dir}{sep}."),
        format!("{dir}{sep}"),
        format!("{dir}{sep}missing"),
        file.display().to_string(),
    ] {
        assert_eq!(
            export_to_folder(&db, &invalid, NAME, false),
            Err("backup.folder".into())
        );
        assert_eq!(
            write_to_folder(&invalid, NAME, b"old"),
            Err("backup.folder".into())
        );
    }
    assert!(!Path::new(&db).exists());
    assert_eq!(count(&dir), 1);
    assert_eq!(fs::read(file).expect("untouched"), b"unrelated");
}

#[cfg(windows)]
#[test]
fn a_windows_picker_grant_without_the_verbatim_prefix_is_accepted() {
    let (tmp, _, _, _) = fixture();
    let dir = grant(tmp.path());
    let ordinary = dir.strip_prefix(r"\\?\").unwrap_or(&dir);
    write_to_folder(ordinary, NAME, b"legacy archive").expect("normal grant");
    assert_eq!(
        fs::read(Path::new(&dir).join(NAME)).expect("saved"),
        b"legacy archive"
    );
}

#[cfg(any(unix, windows))]
#[test]
fn a_directory_replaced_by_a_link_cannot_redirect_a_backup() {
    #[cfg(unix)]
    use std::os::unix::fs::symlink as symlink_dir;
    #[cfg(windows)]
    use std::os::windows::fs::symlink_dir;

    let (tmp, db, _, _) = fixture();
    let dir = grant(tmp.path());
    let outside = tmp.path().join("elsewhere");
    fs::rename(&dir, &outside).expect("moved grant");
    if let Err(error) = symlink_dir(&outside, &dir) {
        if cfg!(windows) && error.raw_os_error() == Some(1314) {
            eprintln!("Windows test account lacks link creation privileges");
            return;
        }
        panic!("cannot create test link: {error}");
    }
    for stage in [false, true] {
        assert_eq!(
            export_to_folder(&db, &dir, NAME, stage),
            Err("backup.folder".into())
        );
    }
    assert_eq!(
        write_to_folder(&dir, NAME, b"legacy"),
        Err("backup.folder".into())
    );
    assert_eq!(count(outside), 0);
}

#[test]
fn failed_exports_leave_no_partial_file_and_can_be_retried() {
    let (tmp, db, _, _) = fixture();
    let dir = grant(tmp.path());
    seed(&db, "Retry");
    // Break the second ordinal so export fails after writing the first chapter.
    let conn = rusqlite::Connection::open(&db).expect("fixture");
    conn.execute("UPDATE chapters SET ordinal=2 WHERE ordinal=1", [])
        .expect("missing ordinal");
    for stage in [true, false] {
        assert_eq!(
            export_to_folder(&db, &dir, NAME, stage),
            Err("backup.export".into())
        );
        assert_eq!(count(&dir), 0);
    }
    conn.execute("UPDATE chapters SET ordinal=1 WHERE ordinal=2", [])
        .expect("repair");
    assert_eq!(export_to_folder(&db, &dir, NAME, false), Ok(None));
    assert_eq!(count(&dir), 1);
}

#[test]
fn competing_uploads_never_replace_a_complete_archive() {
    let (tmp, _, _, _) = fixture();
    let dir = grant(tmp.path());
    let barrier = std::sync::Barrier::new(2);
    let save = |bytes: &[u8]| {
        barrier.wait();
        write_to_folder(&dir, NAME, bytes)
    };
    let (first, second) = std::thread::scope(|scope| {
        let first = scope.spawn(|| save(b"first"));
        let second = save(b"second");
        (first.join().expect("writer"), second)
    });
    let contents = fs::read(Path::new(&dir).join(NAME)).expect("winner");
    let exists = Err("backup.exists".to_owned());
    assert!(
        (first.is_ok() && second == exists && contents == b"first")
            || (second.is_ok() && first == exists && contents == b"second")
    );
    assert_eq!(count(&dir), 1);
}
