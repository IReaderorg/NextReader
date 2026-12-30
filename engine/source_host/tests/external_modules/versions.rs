//! Test-only ABI 1 pairs shared by the offline host and installer checks.
use omnira_source_sdk::protocol::SourceManifest;
use std::ffi::OsStr;

pub const TEST_FILE: &str = "source_en_testsource.wasm";
pub const HTML_FILE: &str = "source_en_freewebnovel.wasm";
pub const TEST_ID: &str = "org.omnira.testsource";
pub const HTML_ID: &str = "org.omnira.en.freewebnovel";
pub const OLD_TEST_ID: &str = "org.nextreader.testsource";
pub const OLD_HTML_ID: &str = "org.nextreader.en.freewebnovel";
pub const TEST_DESCRIPTION: &str = "Offline-friendly dummy Rust WASM source for testing Omnira.";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct Release {
    pub id: &'static str,
    pub baseline: Option<u32>,
    pub version: u32,
}

pub fn selected_release(value: Option<&OsStr>, name: &str) -> Option<Release> {
    let (id, historical, previous, current) = match name {
        TEST_FILE => (TEST_ID, OLD_TEST_ID, 3, 4),
        HTML_FILE => (HTML_ID, OLD_HTML_ID, 2, 3),
        _ => return None,
    };
    let (id, baseline, version) = match value {
        None => (id, Some(1), 1),
        Some(value) => match value.to_str()? {
            "2" => (id, Some(1), 2),
            "previous" => (id, Some(1), previous),
            "current" => (id, Some(1), current),
            "previous-to-current" => (id, Some(previous), current),
            "current-only" => (id, None, current),
            "historical-1" => (historical, Some(1), 1),
            "historical-2" => (historical, Some(1), 2),
            _ => return None,
        },
    };
    Some(Release {
        id,
        baseline,
        version,
    })
}

impl Release {
    pub fn expect_change(self, before: &SourceManifest, after: &SourceManifest) {
        assert_eq!(before.id, self.id);
        assert_eq!(Some(before.version), self.baseline, "wrong pinned original");
        assert_eq!(after.version, self.version, "unexpected source release");
        let mut expected = SourceManifest {
            version: self.version,
            ..before.clone()
        };
        if self.id == TEST_ID && matches!(self.version, 3 | 4) {
            // The v3 wording change belongs only to Test Source. Both current
            // upgrades must preserve every field except the release number.
            let prior = if before.version == 1 {
                "Offline-friendly dummy Rust WASM source for testing NextReader."
            } else {
                TEST_DESCRIPTION
            };
            assert_eq!(before.description, prior);
            expected.description = TEST_DESCRIPTION.into();
        }
        assert!(&expected == after, "unexpected manifest or grant change");
    }
}
