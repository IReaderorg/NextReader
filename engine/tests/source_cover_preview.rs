use nextreader_engine::data::wasm_sources::source_cover_preview;

#[test]
fn unavailable_installation_cannot_echo_private_data_or_create_state() {
    let dir = tempfile::tempdir().expect("empty source directory");
    let path = dir.path().to_str().expect("fixture path");
    let error = source_cover_preview(
        "db",
        path,
        "offline.example",
        &"a".repeat(64),
        "https://example.org/private?token=redacted",
    );
    assert_eq!(error, Err("cover.unavailable".to_owned()));
    assert_eq!(
        std::fs::read_dir(path)
            .expect("unchanged directory")
            .count(),
        0
    );
}
