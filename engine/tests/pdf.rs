use nextreader_engine::api;
use std::io::Write;

// Build independent fixtures with real byte offsets. Physical object order deliberately
// differs from /Kids so that a parser iterating object numbers will fail these tests.
fn assemble(objects: Vec<Vec<u8>>, trailer: &str) -> Vec<u8> {
    let mut file = b"%PDF-1.7\n%\xe2\xe3\xcf\xd3\n".to_vec();
    let mut offsets = Vec::new();
    for (i, object) in objects.iter().enumerate() {
        offsets.push(file.len());
        writeln!(file, "{} 0 obj", i + 1).expect("object");
        file.extend_from_slice(object);
        file.extend_from_slice(b"\nendobj\n");
    }
    let start = file.len();
    writeln!(file, "xref\n0 {}\n0000000000 65535 f ", objects.len() + 1).expect("xref");
    for offset in offsets {
        writeln!(file, "{offset:010} 00000 n ").expect("entry");
    }
    writeln!(
        file,
        "trailer\n<< /Size {} /Root 1 0 R /Info 4 0 R {trailer} >>\nstartxref\n{start}\n%%EOF",
        objects.len() + 1
    )
    .expect("trailer");
    file
}

fn stream(content: &[u8], options: &str) -> Vec<u8> {
    let mut raw = format!("<< /Length {} {options} >>\nstream\n", content.len()).into_bytes();
    raw.extend_from_slice(content);
    raw.extend_from_slice(b"\nendstream");
    raw
}
fn objects(pages: &[Vec<u8>]) -> Vec<Vec<u8>> {
    let kids = (0..pages.len())
        .rev()
        .map(|i| format!("{} 0 R ", 5 + 2 * i))
        .collect::<String>();
    let mut objects = vec![
        b"<< /Type /Catalog /Pages 2 0 R >>".to_vec(),
        format!("<< /Type /Pages /Kids [{kids}] /Count {} >>", pages.len()).into_bytes(),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
            .to_vec(),
        b"<< /Title (Night Watch) /Author (A. Rivers) >>".to_vec(),
    ];
    for page in pages.iter().rev() {
        let contents = objects.len() + 2;
        objects.push(format!("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 3 0 R >> >> /Contents {contents} 0 R >>").into_bytes());
        objects.push(page.clone());
    }
    objects
}
fn page(text: &str) -> Vec<u8> {
    stream(
        format!("BT /F1 12 Tf 72 700 Td ({text}) Tj ET").as_bytes(),
        "",
    )
}
fn paths() -> (tempfile::TempDir, String, String) {
    let dir = tempfile::tempdir().expect("temp");
    let path = dir.path().join("local.PDF").display().to_string();
    let db = dir.path().join("library.db").display().to_string();
    (dir, path, db)
}

#[test]
fn imports_a_local_pdf_in_page_tree_order_with_legacy_page_ranges() {
    let (_tmp, path, db) = paths();
    let pages = (1..=12)
        .map(|i| page(&format!("Page {i:02}.")))
        .collect::<Vec<_>>();
    let file = assemble(objects(&pages), "");
    std::fs::write(&path, &file).expect("fixture");
    let book = api::import_file(db.clone(), path.clone()).expect("PDF import");
    assert_eq!(
        (&book.title[..], &book.author[..], book.chapter_count),
        ("Night Watch", "A. Rivers", 3)
    );
    let titles: Vec<_> = api::contents(db.clone(), book.id)
        .expect("chapters")
        .into_iter()
        .map(|c| c.title)
        .collect();
    assert_eq!(titles, ["Pages 1-5", "Pages 6-10", "Pages 11-12"]);
    assert_eq!(
        api::read_chapter(db.clone(), book.id, 0)
            .expect("first")
            .text,
        "Page 01.\n\nPage 02.\n\nPage 03.\n\nPage 04.\n\nPage 05."
    );
    assert_eq!(
        api::read_chapter(db.clone(), book.id, 2)
            .expect("last")
            .text,
        "Page 11.\n\nPage 12."
    );
    assert_eq!(
        api::import_file(db, path.clone()).expect("repeat").id,
        book.id
    );
    assert_eq!(std::fs::read(path).expect("untouched source"), file);
}

fn unicode_font(doc: &mut Vec<Vec<u8>>, destinations: &[&str]) {
    doc[2]=b"<< /Type /Font /Subtype /Type0 /BaseFont /Fixture /Encoding /Identity-H /ToUnicode 7 0 R >>".to_vec();
    let mappings = destinations
        .iter()
        .enumerate()
        .map(|(i, value)| format!("<{:04X}> <{value}>\n", i + 1))
        .collect::<String>();
    let count = destinations.len();
    let map = format!(
        r#"/CIDInit /ProcSet findresource begin
12 dict begin
begincmap
/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
/CMapName /Fixture def
/CMapType 2 def
1 begincodespacerange
<0000> <FFFF>
endcodespacerange
{count} beginbfchar
{mappings}endbfchar
endcmap
CMapName currentdict /CMap defineresource pop
end
end"#
    );
    doc.push(stream(map.as_bytes(), ""));
}

#[test]
fn honors_unicode_text_maps_and_utf16_metadata_with_a_compressed_text_stream() {
    let (_tmp, path, db) = paths();
    let mut z = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
    z.write_all(b"BT /F1 10 Tf 70 700 Td <0001000200030004> Tj ET")
        .expect("compress");
    let mut data = objects(&[stream(&z.finish().expect("stream"), "/Filter /FlateDecode")]);
    data[3] = b"<< /Title <FEFF6D7752D5> /Author <FEFF03A9> >>".to_vec();
    unicode_font(&mut data, &["6D77", "0020", "03A9", "D83CDF0A"]);
    std::fs::write(&path, assemble(data, "")).expect("Unicode PDF");
    let book = api::import_file(db.clone(), path).expect("Unicode import");
    assert_eq!(
        (book.title, book.author),
        ("海動".to_string(), "Ω".to_string())
    );
    let chapter = api::read_chapter(db, book.id, 0).expect("chapter");
    assert_eq!(chapter.title, "Full Document");
    assert_eq!(chapter.text, "海 Ω🌊");
}

fn rejected(bytes: &[u8]) -> String {
    let (_tmp, path, db) = paths();
    std::fs::write(&path, bytes).expect("fixture");
    let err = api::import_file(db.clone(), path.clone()).expect_err("unsupported file");
    assert!(
        !std::path::Path::new(&db).exists(),
        "import must fail before database initialization"
    );
    assert_eq!(std::fs::read(path).expect("unchanged"), bytes);
    err
}

#[test]
fn rejects_an_encrypted_document_including_ones_with_an_empty_open_password() {
    for password in ["test", ""] {
        let raw = assemble(
            objects(&[page("Private page")]),
            "/ID [<000102030405060708090A0B0C0D0E0F> <000102030405060708090A0B0C0D0E0F>]",
        );
        let mut doc = lopdf::Document::load_mem(&raw).expect("fixture PDF");
        let key = lopdf::EncryptionState::try_from(lopdf::EncryptionVersion::V2 {
            document: &doc,
            owner_password: "fixture",
            user_password: password,
            key_length: 128,
            permissions: lopdf::Permissions::all(),
        })
        .expect("fixture encryption");
        doc.encrypt(&key).expect("encrypt fixture");
        let mut data = Vec::new();
        doc.save_to(&mut data).expect("serialize");
        assert!(rejected(&data).contains("encrypted"));
    }
}

#[test]
fn rejects_scan_only_documents_instead_of_inventing_text() {
    let mut data = objects(&[stream(b"q 100 0 0 100 0 0 cm /Picture Do Q", "")]);
    data[4]=b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /XObject << /Picture 7 0 R >> >> /Contents 6 0 R >>".to_vec();
    data.push(stream(&[0xff],"/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceGray /BitsPerComponent 8"));
    assert!(rejected(&assemble(data, "")).contains("OCR"));
}

#[test]
fn rejects_damaged_missing_and_repeated_pages() {
    for invalid in [
        b"%PDF-1.7\nbroken\n%%EOF".as_slice(),
        b"not a PDF",
        b"%PDF-1.7\n<bad>",
    ] {
        assert!(rejected(invalid).contains("PDF"));
    }
    let mut both = objects(&[page("Text")]);
    both[1] = b"<< /Type /Pages /Kids [5 0 R 5 0 R] /Count 2 >>".to_vec();
    assert!(rejected(&assemble(both, "")).contains("PDF"));
    let mut missing = objects(&[page("Text")]);
    missing[1] = b"<< /Type /Pages /Kids [5 0 R 753 0 R] /Count 2 >>".to_vec();
    assert!(rejected(&assemble(missing, "")).contains("PDF"));
    assert!(rejected(&assemble(objects(&[]), "")).contains("pages"));
}

#[test]
fn enforces_file_page_and_content_limits() {
    let (_tmp, path, db) = paths();
    let input = std::fs::File::create(&path).expect("file");
    input
        .set_len(32 * 1024 * 1024 + 1)
        .expect("sparse oversized file");
    assert!(
        api::import_file(db, path)
            .expect_err("file limit")
            .contains("limit")
    );
    let mut huge = objects(&[page("First")]);
    huge[1] = b"<< /Type /Pages /Kids [5 0 R] /Count 999999999 >>".to_vec();
    assert!(rejected(&assemble(huge, "")).contains("limit"));
    let mut compressed = flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::fast());
    let block = [b' '; 16 * 1024];
    for _ in 0..257 {
        compressed.write_all(&block).expect("inflate test");
    }
    let large = stream(
        &compressed.finish().expect("stream"),
        "/Filter /FlateDecode",
    );
    assert!(rejected(&assemble(objects(&[page("Existing"), large]), "")).contains("limit"));
}

#[test]
fn keeps_actions_inert_and_falls_back_to_a_filename() {
    let (_tmp, path, db) = paths();
    let mut doc = objects(&[page("Keep only this text.")]);
    doc[0]=b"<< /Type /Catalog /Pages 2 0 R /OpenAction << /S /JavaScript /JS (ignore this action) >> >>".to_vec();
    doc[3] = b"<< /Title (   ) >>".to_vec();
    std::fs::write(&path, assemble(doc, "")).expect("fixture");
    let book = api::import_file(db.clone(), path).expect("inert");
    assert_eq!(book.title, "local");
    assert!(book.author.is_empty());
    assert_eq!(
        api::read_chapter(db, book.id, 0).expect("chapter").text,
        "Keep only this text."
    );
}

#[test]
fn refuses_to_save_a_document_with_only_unmapped_glyphs() {
    let mut doc = objects(&[stream(b"BT /F1 12 Tf <000100020003> Tj ET", "")]);
    doc[2] = b"<< /Type /Font /Subtype /Type0 /BaseFont /Fixture /Encoding /Identity-H >>".to_vec();
    assert!(rejected(&assemble(doc, "")).contains("text"));
}

#[test]
fn rejects_a_page_whose_unicode_map_contains_only_replacement_characters() {
    let mut doc = objects(&[stream(b"BT /F1 12 Tf <000100010001> Tj ET", "")]);
    unicode_font(&mut doc, &["FFFD"]);
    assert!(rejected(&assemble(doc, "")).contains("text"));
}

#[test]
fn ignores_image_only_pages_and_preserves_surrounding_page_order() {
    let (_tmp, path, db) = paths();
    let data = assemble(
        objects(&[page("First"), stream(b"q Q", ""), page("Last")]),
        "",
    );
    std::fs::write(&path, data).expect("mixed PDF");
    let book = api::import_file(db.clone(), path).expect("text layers");
    let chapter = api::read_chapter(db, book.id, 0).expect("chapter");
    assert_eq!(chapter.text, "First\n\nLast");
}

#[test]
fn inspects_scanned_pages_and_extracts_embedded_jpeg_cover() {
    use image::{ImageFormat, RgbImage};
    use nextreader_engine::data::pdf::{extract_page_images, inspect_pdf_pages};
    use std::io::Cursor;

    let mut jpeg = Vec::new();
    let img = RgbImage::from_fn(8, 8, |x, y| {
        image::Rgb([(x * 30) as u8, (y * 30) as u8, 200])
    });
    img.write_to(&mut Cursor::new(&mut jpeg), ImageFormat::Jpeg)
        .expect("encode jpeg");

    // Page 1 has both text and an embedded JPEG cover; Page 2 is scan-only.
    let mut data = objects(&[
        page("Chapter One text."),
        stream(b"q 100 0 0 100 0 0 cm /Scan Do Q", ""),
    ]);
    // Page 1 is object index 6 (objects() reverses pages into indices 4..8).
    // Find the two /Type /Page dictionaries and attach our JPEG XObject cleanly.
    let img_obj_num = data.len() + 1;
    data.push(stream(
        &jpeg,
        "/Type /XObject /Subtype /Image /Width 8 /Height 8 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode",
    ));
    for obj in &mut data {
        if obj.starts_with(b"<< /Type /Page ") {
            let text = String::from_utf8_lossy(obj).replace(
                "/Resources << /Font << /F1 3 0 R >> >>",
                &format!(
                    "/Resources << /Font << /F1 3 0 R >> /XObject << /Scan {img_obj_num} 0 R >> >>"
                ),
            );
            *obj = text.into_bytes();
        }
    }

    let raw_pdf = assemble(data, "");
    let info = inspect_pdf_pages(&raw_pdf).expect("inspect pdf");
    assert_eq!(info.page_count, 2);
    assert_eq!(info.text_pages, 1);
    assert_eq!(info.image_only_pages, 1);
    assert!(info.has_cover_image);

    let extracted = extract_page_images(&raw_pdf, 2).expect("extract page 2 image");
    assert_eq!(extracted.len(), 1);
    assert_eq!(extracted[0], jpeg);

    let (_tmp, path, db) = paths();
    std::fs::write(&path, &raw_pdf).expect("write pdf");
    let imported = api::import_file(db.clone(), path).expect("import pdf with cover");
    assert!(imported.has_cover);
    assert!(api::cover(db, imported.id).expect("cover").is_some());
}

#[test]
fn image_aliases_do_not_repeat_allocations_and_distinct_images_keep_their_order() {
    use nextreader_engine::data::pdf::{extract_page_images, inspect_pdf_pages};
    let mut parts = objects(&[stream(b"q /Scan0 Do Q", "")]);
    let first = parts.len() + 1;
    let refs = (0..128)
        .map(|name| format!("/Scan{name} {first} 0 R "))
        .collect::<String>();
    parts[4] = format!(
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792]
         /Resources << /Font << /F1 3 0 R >> /XObject << {refs}/Last {} 0 R >> >>
         /Contents 6 0 R >>",
        first + 1
    )
    .into_bytes();
    for content in [b"first".as_slice(), b"second".as_slice()] {
        parts.push(stream(
            content,
            "/Type /XObject /Subtype /Image /Filter /DCTDecode",
        ));
    }
    let bytes = assemble(parts, "");
    let info = inspect_pdf_pages(&bytes).expect("image-only page");
    assert_eq!(info.image_only_pages, 1);
    let extracted = extract_page_images(&bytes, 1).expect("raw JPEG resources");
    assert_eq!(extracted, [b"first".to_vec(), b"second".to_vec()]);
}

#[test]
fn inspection_and_image_extraction_reject_oversized_pdf_input_before_parsing() {
    use nextreader_engine::data::pdf::{extract_page_images, inspect_pdf_pages};
    let oversized = vec![0; 32 * 1024 * 1024 + 1];
    for failure in [
        inspect_pdf_pages(&oversized).expect_err("oversize"),
        extract_page_images(&oversized, 1).expect_err("oversize"),
    ] {
        assert!(failure.contains("limits"));
    }
}

#[test]
fn excessive_image_fanout_fails_explicit_extraction_without_hiding_readable_text() {
    use nextreader_engine::data::pdf::extract_page_images;
    let mut parts = objects(&[page("Page text.")]);
    let mut refs = String::new();
    for index in 0..257 {
        use std::fmt::Write as _;
        write!(refs, "/Scan{index} {} 0 R ", parts.len() + 1).expect("reference");
        parts.push(stream(
            &[1, 2, 3],
            "/Type /XObject /Subtype /Image /Filter /DCTDecode",
        ));
    }
    parts[4] = format!(
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792]
         /Resources << /Font << /F1 3 0 R >> /XObject << {refs} >> >>
         /Contents 6 0 R >>"
    )
    .into_bytes();
    let bytes = assemble(parts, "");
    assert!(
        extract_page_images(&bytes, 1)
            .expect_err("many images")
            .contains("limits")
    );
    let (_tmp, path, db) = paths();
    std::fs::write(&path, bytes).expect("fixture");
    let book = api::import_file(db.clone(), path).expect("readable text");
    assert_eq!(
        api::read_chapter(db.clone(), book.id, 0)
            .expect("text")
            .text,
        "Page text."
    );
    api::release_idle_library(db);
}
