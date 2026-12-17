use image::{DynamicImage, ImageFormat, load_from_memory};
use nextreader_engine::api::cover_thumbnail;
use std::io::Cursor;

fn image(width: u32, height: u32) -> Vec<u8> {
    let mut out = Cursor::new(Vec::new());
    DynamicImage::new_rgba8(width, height)
        .write_to(&mut out, ImageFormat::Png)
        .expect("encode");
    out.into_inner()
}

#[test]
fn thumbnail_checks_display_budget_before_resizing_and_removes_source_metadata() {
    let source = image(800, 1200);
    let preview = cover_thumbnail(source.clone()).expect("thumbnail");
    let checked = load_from_memory(&preview).expect("displayable");
    assert_eq!((checked.width(), checked.height()), (360, 540));
    assert_ne!(preview, source);
    let small = load_from_memory(&cover_thumbnail(image(12, 16)).expect("small"))
        .expect("small displayable");
    assert_eq!((small.width(), small.height()), (12, 16));
    for invalid in [
        vec![],
        b"<svg onload='x()'/>".to_vec(),
        image(4097, 4),
        source[..60].to_vec(),
        vec![0; 4 * 1024 * 1024 + 1],
    ] {
        assert!(cover_thumbnail(invalid).is_err());
    }
}
