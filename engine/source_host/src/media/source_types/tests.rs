use super::{Advertisement, INVALID, PackageTypes, SECTION, SourceTypes, VERSION};
use std::collections::BTreeMap;
use wasmi::{Engine, Module};

// A valid module header followed only by custom sections. No guest exports,
// instantiation, filesystem, network, or external WASM producer are needed.
fn module(sections: &[(&str, &[u8])]) -> Module {
    fn length(out: &mut Vec<u8>, mut n: usize) {
        while n >= 128 {
            out.push((n as u8 & 0x7f) | 0x80);
            n >>= 7;
        }
        out.push(n as u8);
    }

    let mut wasm = b"\0asm\x01\0\0\0".to_vec();
    for &(name, body) in sections {
        let mut section = Vec::new();
        length(&mut section, name.len());
        section.extend_from_slice(name.as_bytes());
        section.extend_from_slice(body);
        wasm.push(0);
        length(&mut wasm, section.len());
        wasm.extend_from_slice(&section);
    }
    Module::new(&Engine::default(), wasm.as_slice()).expect("valid custom sections")
}

fn read(body: &[u8]) -> PackageTypes {
    PackageTypes::read(&module(&[(SECTION, body)])).expect("valid package tags")
}

fn reject(sections: &[(&str, &[u8])]) {
    assert!(matches!(
        PackageTypes::read(&module(sections)),
        Err(error) if error == INVALID
    ));
}

fn advertised(version: u32) -> Advertisement {
    Advertisement {
        version,
        kinds: vec!["serial".into(), "movie".into(), "future.kind".into()],
        capabilities: vec!["video".into()],
        required: false,
    }
}

#[test]
fn display_types_preserve_legacy_and_do_not_enable_capabilities() {
    assert_eq!(SourceTypes::labels(None, None), ["novel"]);
    let labels: SourceTypes =
        serde_json::from_str(r#"["anime","serial","series","future","audio"]"#).expect("tags");
    assert_eq!(
        SourceTypes::labels(Some(&labels), None),
        ["anime", "series", "audio"]
    );
    for invalid in [r#"[]"#, r#"["movie","movie"]"#, r#"["bad label"]"#] {
        assert!(serde_json::from_str::<SourceTypes>(invalid).is_err());
    }
}

#[test]
fn absent_section_uses_only_a_supported_advertisement_or_the_legacy_default() {
    let plain = PackageTypes::read(&module(&[])).expect("untagged guest");
    assert_eq!(plain.for_source("fixture", None), ["novel"]);
    let other = module(&[("omnira.types.v2", b"not v1"), ("unrelated", b"\xff")]);
    let types = PackageTypes::read(&other).expect("unrelated sections");
    assert_eq!(
        types.for_source("fixture", Some(&advertised(VERSION))),
        ["series", "movie"]
    );
    assert_eq!(
        types.for_source("fixture", Some(&advertised(VERSION + 1))),
        ["novel"]
    );
}

#[test]
fn explicit_tags_are_ordered_per_variant_and_do_not_leak_to_other_ids() {
    let body = br#"{
        "fixture.pages":["manhwa","manga","manhua","novel"],
        "fixture.watch":["anime","serial","movie","series","audio","future_kind"],
        "fixture.future":["unknown.v2"]
    }"#;
    let package = module(&[("other", b"ignore"), (SECTION, body), ("other", b"ignore")]);
    let types = PackageTypes::read(&package).expect("multiple variants");
    let media = advertised(VERSION);
    assert_eq!(
        types.for_source("fixture.pages", Some(&media)),
        ["manhwa", "manga", "manhua", "novel"]
    );
    assert_eq!(
        types.for_source("fixture.watch", None),
        ["anime", "series", "movie", "audio"]
    );
    assert!(types.for_source("fixture.future", Some(&media)).is_empty());
    assert_eq!(types.for_source("fixture", None), ["novel"]);
    assert_eq!(
        types.for_source("fixture", Some(&media)),
        ["series", "movie"]
    );
    assert!(!super::super::supports(&media, "manga"));
}

#[test]
fn conflicting_sections_or_repeated_variant_ids_are_ambiguous() {
    let body = br#"{"fixture":["movie"]}"#;
    reject(&[(SECTION, body), ("other", b""), (SECTION, body)]);
    reject(&[(SECTION, br#"{"fixture":["movie"],"fixture":["novel"]}"#)]);
}

#[test]
fn a_malformed_row_rejects_the_package_instead_of_using_a_partial_declaration() {
    let invalid: &[&[u8]] = &[
        b"",
        b"\xff",
        b"{",
        b"{}",
        b"[]",
        br#"{"":["novel"]}"#,
        br#"{"bad/id":["manga"]}"#,
        br#"{"fixture":"movie"}"#,
        br#"{"fixture":[]}"#,
        br#"{"fixture":[null]}"#,
        br#"{"fixture":["movie","movie"]}"#,
        br#"{"fixture":[""]}"#,
        br#"{"fixture":["Movie"]}"#,
        br#"{"fixture":["bad label"]}"#,
        br#"{"fixture":["anime"],"broken":["a/b"]}"#,
    ];
    for body in invalid {
        reject(&[(SECTION, body)]);
    }
}

#[test]
fn section_size_is_bounded_before_decoding_even_with_trailing_whitespace() {
    let mut body = br#"{"fixture":["audio"]}"#.to_vec();
    body.resize(32 * 1024, b' ');
    assert_eq!(read(&body).for_source("fixture", None), ["audio"]);
    body.push(b' ');
    reject(&[(SECTION, &body)]);
}

#[test]
fn variant_count_and_id_length_have_inclusive_limits() {
    let long = "a".repeat(120);
    let mut rows: BTreeMap<_, _> = (1..32)
        .map(|index| (format!("id.{index}"), ["movie"]))
        .collect();
    rows.insert(long.clone(), ["manga"]);
    let bytes = serde_json::to_vec(&rows).expect("32 variants");
    assert_eq!(read(&bytes).for_source(&long, None), ["manga"]);
    rows.insert("extra".into(), ["audio"]);
    reject(&[(SECTION, &serde_json::to_vec(&rows).expect("33 variants"))]);
    rows.clear();
    rows.insert("a".repeat(121), ["novel"]);
    reject(&[(SECTION, &serde_json::to_vec(&rows).expect("long id"))]);
}

#[test]
fn optional_tokens_still_obey_count_and_byte_limits() {
    let encode = |tags: &[String]| {
        serde_json::to_vec(&BTreeMap::from([("fixture", tags)])).expect("tag declaration")
    };
    let mut tags: Vec<_> = (1..15).map(|i| format!("future-{i}")).collect();
    tags.push("x".repeat(64));
    tags.push("anime".into());
    assert_eq!(read(&encode(&tags)).for_source("fixture", None), ["anime"]);
    tags.push("movie".into());
    reject(&[(SECTION, &encode(&tags))]);
    reject(&[(SECTION, &encode(&["x".repeat(65)]))]);
}
