use super::*;
use std::io::{Seek, Write};
use zip::{ZipWriter, write::SimpleFileOptions};

fn archive(names: &[&str]) -> File {
    let mut zip = ZipWriter::new(tempfile::tempfile().expect("synthetic ZIP"));
    for name in names {
        zip.start_file(*name, SimpleFileOptions::default())
            .expect("file");
        zip.write_all(b"synthetic bytes").expect("content");
    }
    let mut file = zip.finish().expect("finish ZIP");
    file.rewind().expect("start ZIP");
    file
}

#[test]
fn portable_copy_is_published_only_once_after_every_required_file() {
    let parent = tempfile::tempdir().expect("portable parent");
    let selected = parent.path().to_str().expect("folder");
    let destination = parent.path().join("Omnira-v2.0.0");
    install(archive(REQUIRED), selected, "2.0.0", || Ok(())).expect("complete release");
    for file in REQUIRED {
        assert_eq!(
            std::fs::read(destination.join(file)).expect("runtime"),
            b"synthetic bytes"
        );
    }
    #[cfg(windows)]
    assert_eq!(
        std::fs::read(destination.join("omnira.exe:Zone.Identifier")).expect("internet zone"),
        b"[ZoneTransfer]\r\nZoneId=3\r\n"
    );
    let existing = destination.join("omnira.exe");
    std::fs::write(&existing, b"existing install").expect("existing file");
    assert!(install(archive(REQUIRED), selected, "2.0.0", || Ok(())).is_err());
    assert_eq!(
        std::fs::read(existing).expect("unchanged"),
        b"existing install"
    );
}

#[test]
fn signed_workflow_layout_keeps_nested_assets_and_native_libraries() {
    let parent = tempfile::tempdir().expect("portable parent");
    let mut files = REQUIRED.to_vec();
    files.extend([
        "LICENSE",
        "NOTICE.md",
        "native_assets.json",
        "file_selector_windows_plugin.dll",
        "data/flutter_assets/assets/l10n/en.json",
    ]);
    install(
        archive(&files),
        parent.path().to_str().expect("folder"),
        "2.0.0",
        || Ok(()),
    )
    .expect("portable release layout");
    for file in files {
        assert_eq!(
            std::fs::read(parent.path().join("Omnira-v2.0.0").join(file)).expect("published file"),
            b"synthetic bytes"
        );
    }
}

#[test]
fn unsafe_incomplete_duplicate_or_cancelled_extraction_never_publishes() {
    let parent = tempfile::tempdir().expect("portable parent");
    let selected = parent.path().to_str().expect("folder");
    for bad in [
        "../another.exe",
        "data/../outside",
        "data//empty",
        "C:/hi",
        "data/file:stream",
        "data/CON.txt",
        "data/aux ",
        r"data\escape",
        "unknown.exe",
    ] {
        assert!(!allowed(bad), "{bad}");
    }
    let mut duplicate = REQUIRED.to_vec();
    duplicate.push("data/APP.so");
    assert!(install(archive(&duplicate), selected, "2.0.0", || Ok(())).is_err());
    assert!(install(archive(&REQUIRED[1..]), selected, "2.0.0", || Ok(())).is_err());
    let count = std::cell::Cell::new(0);
    let result = install(archive(REQUIRED), selected, "2.0.0", || {
        count.set(count.get() + 1);
        if count.get() > 3 {
            Err("update.cancelled".into())
        } else {
            Ok(())
        }
    });
    assert_eq!(result.expect_err("cancelled"), "update.cancelled");
    assert_eq!(
        parent.path().read_dir().expect("portable parent").count(),
        0
    );
}
