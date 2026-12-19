use super::*;
use std::io::{Seek, SeekFrom};

fn sample(bytes: &[u8], preset: Preset) -> File {
    let mut input = tempfile::tempfile().expect("private input");
    input.write_all(bytes).expect("input");
    input.rewind().expect("start");
    let mut output = tempfile::tempfile().expect("snapshot");
    seal(
        "test",
        Recipe::preset(preset, 42),
        &mut input,
        &mut output,
        || false,
    )
    .expect("record");
    output.rewind().expect("start");
    output
}

#[test]
fn the_digest_covers_metadata_and_content_even_for_recovery_fixtures() {
    let mut file = sample(DAMAGED_BYTES, Preset::Corrupted);
    let mut copy = Vec::new();
    open("test", &mut file)
        .expect("valid")
        .copy_to(&mut copy, || false)
        .expect("verified");
    assert_eq!(copy, DAMAGED_BYTES);
    file.rewind().expect("start");
    assert!(matches!(open("other", &mut file), Err(Error::Damaged)));
    let size = file.metadata().expect("size").len();
    for offset in [size - DIGEST_BYTES as u64 - 2, size - 1] {
        let mut bad = sample(DAMAGED_BYTES, Preset::Corrupted);
        bad.seek(SeekFrom::Start(offset)).expect("position");
        let mut byte = [0];
        bad.read_exact(&mut byte).expect("read");
        bad.seek(SeekFrom::Start(offset)).expect("position");
        bad.write_all(&[byte[0] ^ 1]).expect("flip");
        bad.rewind().expect("start");
        assert_eq!(
            open("test", &mut bad)
                .expect("metadata")
                .copy_to(&mut std::io::sink(), || false),
            Err(Error::Damaged)
        );
    }
}

#[test]
fn malformed_lengths_versions_metadata_and_extra_bytes_fail_closed() {
    let mut file = sample(DAMAGED_BYTES, Preset::Corrupted);
    let mut original = Vec::new();
    file.read_to_end(&mut original).expect("package");
    let replace = |from: &[u8], to: &[u8]| {
        assert_eq!(from.len(), to.len());
        let index = original
            .windows(from.len())
            .position(|s| s == from)
            .expect("field");
        let mut altered = original.clone();
        altered[index..index + from.len()].copy_from_slice(to);
        altered
    };
    let mut overflow = original.clone();
    overflow[MAGIC.len()..MAGIC.len() + 4].copy_from_slice(&u32::MAX.to_le_bytes());
    let mut extra = original.clone();
    extra.push(0);
    for (bytes, expected) in [
        (original[..3].to_vec(), Error::Damaged),
        (overflow, Error::Limit),
        (extra, Error::Damaged),
        (
            replace(br#""fixtureVersion":1"#, br#""fixtureVersion":0"#),
            Error::Incompatible,
        ),
        (replace(br#""seed":42"#, br#""seed":43"#), Error::Damaged),
        (replace(br#""seed":42"#, br#""path":42"#), Error::Damaged),
    ] {
        let mut candidate = tempfile::tempfile().expect("private file");
        candidate.write_all(&bytes).expect("package");
        candidate.rewind().expect("start");
        let result = open("test", &mut candidate)
            .and_then(|bundle| bundle.copy_to(&mut std::io::sink(), || false));
        assert_eq!(result, Err(expected));
    }
}

#[test]
fn copy_is_bounded_and_can_stop_before_any_or_midway_through_output() {
    let input = vec![42; BLOCK * 3 + 1];
    let mut file = sample(&input, Preset::Small);
    let mut partial = Vec::new();
    let mut ticks = 0;
    let err = open("test", &mut file)
        .expect("header")
        .copy_to(&mut partial, || {
            ticks += 1;
            ticks > 1
        });
    assert_eq!(err, Err(Error::Interrupted));
    assert_eq!(partial.len(), BLOCK);
    file.rewind().expect("start");
    assert_eq!(
        open("test", &mut file)
            .expect("header")
            .copy_to(&mut std::io::sink(), || true),
        Err(Error::Interrupted)
    );
    let mut too_large = tempfile::tempfile().expect("oversized source");
    too_large.set_len(MAX_BYTES + 1).expect("sparse length");
    let mut empty = tempfile::tempfile().expect("no output");
    assert!(matches!(
        seal(
            "name",
            Recipe::preset(Preset::Empty, 0),
            &mut too_large,
            &mut empty,
            || false
        ),
        Err(Error::Limit)
    ));
    assert_eq!(empty.metadata().expect("empty").len(), 0);
}
