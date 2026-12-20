use image::{DynamicImage, ImageFormat};
use nextreader_engine::data::{ownership, reader_paper as paper};
use std::fs;
use std::io::Cursor;
use std::path::PathBuf;

fn library() -> (tempfile::TempDir, String, PathBuf) {
    let dir = tempfile::tempdir().expect("private temporary library");
    let db = dir.path().join("library.sqlite3").display().to_string();
    let folder = dir.path().join("reader-paper-v1");
    (dir, db, folder)
}

fn encode(image: DynamicImage, format: ImageFormat) -> Vec<u8> {
    let mut output = Cursor::new(Vec::new());
    image.write_to(&mut output, format).expect("fixture");
    output.into_inner()
}

fn png(w: u32, h: u32) -> Vec<u8> {
    encode(DynamicImage::new_rgba8(w, h), ImageFormat::Png)
}

fn rotated_photo() -> Vec<u8> {
    let mut jpeg = encode(DynamicImage::new_rgb8(5, 3), ImageFormat::Jpeg);
    // Little-endian EXIF orientation 6. The trailing metadata must never persist.
    let exif = b"Exif\0\0II\x2a\0\x08\0\0\0\x01\0\x12\x01\x03\0\x01\0\0\0\x06\0\0\0\0\0\0\0private-location";
    let mut header = vec![0xff, 0xe1];
    header.extend_from_slice(&((exif.len() + 2) as u16).to_be_bytes());
    header.extend_from_slice(exif);
    jpeg.splice(2..2, header);
    jpeg
}

#[test]
fn preview_and_saved_pixels_match_without_exif_or_original_files() {
    let (_root, db, folder) = library();
    let camera = rotated_photo();
    let cover = nextreader_engine::api::cover_thumbnail(camera.clone()).expect("cover thumbnail");
    let thumbnail = image::load_from_memory(&cover).expect("thumbnail");
    assert_eq!((thumbnail.width(), thumbnail.height()), (5, 3));
    let preview = paper::prepare(&camera).expect("oriented preview");
    let image = image::load_from_memory_with_format(&preview, ImageFormat::Png).expect("PNG");
    assert_eq!((image.width(), image.height()), (3, 5));
    assert_eq!(paper::prepare(&preview).expect("canonical"), preview);
    assert_eq!(paper::selection(&db), Ok(None));
    assert!(!folder.exists());

    let id = paper::replace(&db, None, &camera).expect("install");
    assert_eq!(paper::selection(&db), Ok(Some(id.clone())));
    assert_eq!(paper::read(&db, &id), Ok(preview));
    for entry in fs::read_dir(&folder).expect("private folder") {
        let data = fs::read(entry.expect("entry").path()).expect("regular file");
        assert!(!data.windows(16).any(|s| s == b"private-location"));
    }
    assert!(!std::path::Path::new(&db).exists());
    let large = paper::prepare(&png(1800, 900)).expect("resize");
    let result = image::load_from_memory(&large).expect("decoded");
    assert_eq!((result.width(), result.height()), (1440, 720));
}

#[test]
fn invalid_or_oversized_replacements_leave_the_current_photo_untouched() {
    let (_root, db, _) = library();
    let saved = png(3, 4);
    let id = paper::replace(&db, None, &saved).expect("save");
    let expected = paper::read(&db, &id).expect("read");
    let mut animation = png(2, 1);
    let mut crc = flate2::Crc::new();
    let chunk = b"acTL\0\0\0\x02\0\0\0\0";
    crc.update(chunk);
    let mut actl = 8u32.to_be_bytes().to_vec();
    actl.extend_from_slice(chunk);
    actl.extend_from_slice(&crc.sum().to_be_bytes());
    animation.splice(33..33, actl);
    for invalid in [
        vec![],
        b"<svg/>".to_vec(),
        b"GIF89a".to_vec(),
        saved[..32].to_vec(),
        animation,
    ] {
        assert_eq!(
            paper::replace(&db, Some(&id), &invalid),
            Err("paper.invalid".into())
        );
    }
    for huge in [vec![0; 4 * 1024 * 1024 + 1], png(4097, 1), png(2048, 2049)] {
        assert_eq!(
            paper::replace(&db, Some(&id), &huge),
            Err("paper.limit".into())
        );
    }
    assert_eq!(paper::selection(&db), Ok(Some(id.clone())));
    assert_eq!(paper::read(&db, &id), Ok(expected));
}

#[test]
fn replace_and_remove_require_the_reviewed_selection_even_after_reimport() {
    let (_root, db, folder) = library();
    let photo = png(7, 9);
    let old = paper::replace(&db, None, &photo).expect("save");
    let next = paper::replace(&db, Some(&old), &png(4, 3)).expect("replace");
    let stale = || "paper.stale".to_owned();
    assert_eq!(paper::replace(&db, None, &photo), Err(stale()));
    assert_eq!(paper::replace(&db, Some(&old), &photo), Err(stale()));
    assert_eq!(paper::read(&db, &old), Err(stale()));
    assert_eq!(paper::remove(&db, &old), Err(stale()));
    assert_eq!(paper::remove(&db, "../library.sqlite3"), Err(stale()));
    assert_eq!(paper::selection(&db), Ok(Some(next.clone())));
    paper::remove(&db, &next).expect("remove copy");
    assert_eq!(paper::selection(&db), Ok(None));
    assert_eq!(paper::remove(&db, &next), Err(stale()));
    let current = paper::replace(&db, None, &photo).expect("reimport");
    assert_ne!(old, current);
    assert_eq!(paper::remove(&db, &old), Err(stale()));
    paper::remove(&db, &current).expect("clear again");
    assert!(!folder.join("current").exists());
    assert!(!folder.join(".pending").exists());
}

#[test]
fn private_record_refuses_aliases_and_foreign_state_and_recovers_corruption() {
    let (root, db, folder) = library();
    let guard = ownership::exclusive(root.path()).expect("profile reset");
    assert!(paper::replace(&db, None, &png(1, 2)).is_err());
    assert!(!folder.exists());
    drop(guard);

    let id = paper::replace(&db, None, &png(1, 2)).expect("install");
    let file = folder.join("current");
    let alias = root.path().join("foreign");
    fs::hard_link(&file, &alias).expect("alias");
    assert!(paper::read(&db, &id).is_err());
    assert!(paper::remove(&db, &id).is_err());
    assert!(paper::replace(&db, Some(&id), &png(2, 3)).is_err());
    assert_eq!(
        fs::read(&alias).expect("foreign"),
        fs::read(&file).expect("original")
    );
    fs::remove_file(alias).expect("unlink test alias");

    let mut bytes = fs::read(&file).expect("stored");
    bytes.pop();
    fs::write(&file, bytes).expect("simulate damage");
    let broken = paper::selection(&db).expect("inspect").expect("owned");
    assert_eq!(paper::read(&db, &broken), Err("paper.damaged".into()));
    assert!(paper::remove(&db, &id).is_err());
    paper::remove(&db, &broken).expect("clear reviewed damage");
    fs::write(&file, b"unrelated").expect("foreign");
    assert!(paper::selection(&db).is_err());
    assert!(paper::replace(&db, None, &png(1, 2)).is_err());
    assert!(paper::remove(&db, &broken).is_err());
    assert_eq!(fs::read(&file).expect("preserved"), b"unrelated");
}

#[test]
fn a_failed_publication_never_deletes_the_old_file_or_a_foreign_staging_entry() {
    let (_root, db, folder) = library();
    let first = paper::replace(&db, None, &png(2, 3)).expect("first");
    let old = paper::read(&db, &first).expect("bytes");
    let stage = folder.join(".pending");
    fs::write(&stage, b"foreign").expect("blocked stage");
    assert!(paper::replace(&db, Some(&first), &png(3, 4)).is_err());
    assert_eq!(paper::read(&db, &first), Ok(old));
    assert_eq!(fs::read(&stage).expect("preserved"), b"foreign");
    fs::remove_file(&stage).expect("clear foreign");
    fs::copy(folder.join("current"), &stage).expect("simulated interrupted stage");
    let second = paper::replace(&db, Some(&first), &png(3, 4)).expect("retry");
    assert!(!stage.exists());
    assert_eq!(paper::selection(&db), Ok(Some(second)));
}

#[test]
fn fully_transparent_pixels_are_cleared_even_after_the_paper_is_resized() {
    // Averaging a barely visible pixel with transparent neighbors can round
    // alpha to zero while leaving nonzero color channels in the thumbnail.
    let mut image = image::RgbaImage::from_pixel(3600, 3, image::Rgba([1, 2, 3, 0]));
    image.put_pixel(1, 1, image::Rgba([240, 40, 100, 1]));
    let data = encode(DynamicImage::ImageRgba8(image), ImageFormat::Png);
    let preview = paper::prepare(&data).expect("resize");
    let rendered = image::load_from_memory(&preview)
        .expect("preview pixels")
        .into_rgba8();
    assert!(
        rendered
            .pixels()
            .all(|pixel| pixel[3] != 0 || pixel.0 == [0; 4])
    );
    assert_eq!(paper::prepare(&preview).expect("repeat"), preview);
}

#[test]
fn a_competing_paper_writer_does_not_replace_the_selection() {
    let (_root, db, folder) = library();
    let raw = png(3, 4);
    let selected = paper::replace(&db, None, &raw).expect("set");
    let writer = fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(folder.join(".writer.lock"))
        .expect("open lock");
    writer.try_lock().expect("lock");
    assert_eq!(
        paper::replace(&db, Some(&selected), &png(4, 3)),
        Err("paper.busy".into())
    );
    assert_eq!(paper::remove(&db, &selected), Err("paper.busy".into()));
    drop(writer);
    assert_eq!(paper::selection(&db), Ok(Some(selected.clone())));
    paper::remove(&db, &selected).expect("retry");
}
