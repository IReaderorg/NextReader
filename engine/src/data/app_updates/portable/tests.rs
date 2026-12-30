use super::*;
use std::io::{Seek, Write};
use zip::{ZipWriter, write::SimpleFileOptions};

fn image(machine: u16) -> Vec<u8> {
    let mut bytes = vec![0; 512];
    bytes[..2].copy_from_slice(b"MZ");
    bytes[60..64].copy_from_slice(&128u32.to_le_bytes());
    bytes[128..132].copy_from_slice(b"PE\0\0");
    bytes[132..134].copy_from_slice(&machine.to_le_bytes());
    bytes[148..150].copy_from_slice(&240u16.to_le_bytes());
    bytes[152..154].copy_from_slice(&0x20bu16.to_le_bytes());
    bytes
}

fn contents(name: &str) -> Vec<u8> {
    match name {
        "omnira.exe"
        | "omnira_engine.dll"
        | "flutter_windows.dll"
        | "file_selector_windows_plugin.dll" => image(0x8664),
        _ => b"synthetic bytes".to_vec(),
    }
}

fn archive(names: &[&str]) -> File {
    archive_with(names, contents)
}

fn archive_with(names: &[&str], content: impl Fn(&str) -> Vec<u8>) -> File {
    let mut zip = ZipWriter::new(tempfile::tempfile().expect("synthetic ZIP"));
    for name in names {
        zip.start_file(*name, SimpleFileOptions::default())
            .expect("file");
        zip.write_all(&content(name)).expect("content");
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
            contents(file)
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
            contents(file)
        );
    }
}

#[test]
fn a_mislabeled_windows_x64_bundle_never_publishes_a_partial_runtime() {
    let parent = tempfile::tempdir().expect("portable parent");
    let selected = parent.path().to_str().expect("folder");
    let mut files = REQUIRED.to_vec();
    files.push("file_selector_windows_plugin.dll");
    let mut invalid_offset = image(0x8664);
    invalid_offset[60..64].copy_from_slice(&u32::MAX.to_le_bytes());
    let mut pe32 = image(0x8664);
    pe32[152..154].copy_from_slice(&0x10bu16.to_le_bytes());
    for (wrong, bytes) in [
        ("omnira.exe", image(0xaa64)),
        ("flutter_windows.dll", image(0x014c)),
        ("omnira_engine.dll", b"not a PE".to_vec()),
        ("omnira_engine.dll", invalid_offset),
        ("omnira.exe", pe32),
        ("file_selector_windows_plugin.dll", image(0xaa64)),
    ] {
        let zip = archive_with(&files, |name| {
            if name == wrong {
                bytes.clone()
            } else {
                contents(name)
            }
        });
        assert_eq!(
            install(zip, selected, "2.0.0", || Ok(())).expect_err(wrong),
            INVALID
        );
        assert_eq!(
            parent.path().read_dir().expect("portable parent").count(),
            0
        );
    }
    install(archive(&files), selected, "2.0.0", || Ok(())).expect("retry with x64 runtime");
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
