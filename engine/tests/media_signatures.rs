//! Omnira 1.0 native callers pass individual arguments, including consent.
use nextreader_engine::{
    api,
    data::wasm_sources::WasmSourceSelection,
    domain::{offline_media::OfflineCaptionList, video::VideoQualityPage},
};

type SaveCaption = fn(
    String,
    String,
    String,
    u32,
    String,
    String,
    Option<u32>,
    bool,
    bool,
) -> Result<OfflineCaptionList, String>;
type PrepareImport = fn(
    String,
    String,
    WasmSourceSelection,
    String,
    String,
    Vec<String>,
    String,
    bool,
) -> Result<String, String>;
type FinishImport = fn(
    String,
    String,
    WasmSourceSelection,
    String,
    String,
    Vec<String>,
    String,
    String,
    bool,
) -> Result<u32, String>;
type ResolveVideo = fn(
    String,
    WasmSourceSelection,
    String,
    String,
    u32,
    String,
    String,
    bool,
) -> Result<VideoQualityPage, String>;

const SAVE_CAPTION: SaveCaption = api::offline_media_save_caption;
const PREPARE_IMPORT: PrepareImport = api::wasm_attachment_prepare_import;
const FINISH_IMPORT: FinishImport = api::wasm_attachment_finish_import;
const RESOLVE_VIDEO: ResolveVideo = api::wasm_video_resolve;

// A denied call must return before opening either a database or a directory.
const NO_PATH: &str = "\0";
const ORIGIN: &str = "https://fixture.invalid";
const BOOK: &str = "https://fixture.invalid/book";

fn selection() -> WasmSourceSelection {
    WasmSourceSelection {
        source_id: "test.fixture.novel".into(),
        expected_sha256: "a".repeat(64),
        expected_origins: vec![ORIGIN.into()],
        expected_cover_origins: vec![],
    }
}

#[test]
fn caption_save_requires_approval_and_non_private_playback() {
    for (approved, incognito) in [(false, false), (true, true), (false, true)] {
        let result = SAVE_CAPTION(
            NO_PATH.into(),
            "b".repeat(64),
            "c".repeat(64),
            2,
            "en".into(),
            "d".repeat(64),
            Some(1),
            approved,
            incognito,
        );
        assert_eq!(
            result.expect_err("caption save allowed"),
            "video.permission"
        );
    }
}

#[test]
fn attachment_import_requires_consent_at_both_steps() {
    let prepare = PREPARE_IMPORT(
        NO_PATH.into(),
        NO_PATH.into(),
        selection(),
        BOOK.into(),
        "b".repeat(64),
        vec![ORIGIN.into()],
        "import-1".into(),
        false,
    );
    assert_eq!(prepare.expect_err("import prepared"), "source.permission");

    // A correctly sized receipt must never substitute for consent.
    let finish = FINISH_IMPORT(
        NO_PATH.into(),
        NO_PATH.into(),
        selection(),
        BOOK.into(),
        "b".repeat(64),
        vec![ORIGIN.into()],
        "import-1".into(),
        "c".repeat(64),
        false,
    );
    assert_eq!(finish.expect_err("import finished"), "source.permission");
}

#[test]
fn video_resolution_requires_consent_even_with_a_review_token() {
    let result = RESOLVE_VIDEO(
        NO_PATH.into(),
        selection(),
        BOOK.into(),
        "b".repeat(64),
        1,
        "c".repeat(64),
        "resolve-1".into(),
        false,
    );
    assert_eq!(result.expect_err("video resolved"), "video.permission");
}
