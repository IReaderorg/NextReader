use nextreader_engine::api::{create_lock_verifier, verify_lock_secret};

#[test]
fn local_lock_salts_every_verifier_and_never_accepts_damaged_or_unbounded_records() {
    let password = "our private shelf 雪";
    let first = create_lock_verifier(password.into()).expect("create verifier");
    let other = create_lock_verifier(password.into()).expect("independent salt");
    assert!(first.starts_with("$argon2id$v=19$m=19456,t=2,p=1$"));
    assert!(!first.contains(password));
    assert_ne!(first, other);
    assert!(verify_lock_secret(password.into(), first.clone()).expect("correct secret"));
    assert!(!verify_lock_secret("wrong code".into(), first.clone()).expect("wrong secret"));
    for invalid in [
        "".into(),
        "bad record".into(),
        first.replace("m=19456", "m=1048576"),
        first.replace("t=2", "t=0"),
        "$".repeat(4096),
    ] {
        assert!(verify_lock_secret(password.into(), invalid).is_err());
    }
    for invalid in ["".into(), "1".repeat(1025)] {
        assert!(create_lock_verifier(invalid.clone()).is_err());
        assert!(verify_lock_secret(invalid, first.clone()).is_err());
    }
}
