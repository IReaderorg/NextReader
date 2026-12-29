use super::*;

#[test]
fn pending_handoffs_expire_on_claim_and_before_publication() {
    let now = Instant::now();
    let mut list = Receipts::default();
    let first = list.issue("state".into(), None, None, now).expect("issue");
    assert_eq!(first.len(), 32);
    let held = list
        .take(&first, now + Duration::from_secs(310))
        .expect("desktop timeout plus grace");
    assert!(list.take(&first, now).is_err());
    assert!(held.matches("state", now + Duration::from_secs(310)));
    assert!(!held.matches("state", now + TTL));
    assert!(!held.matches("replaced", now));

    let late = list.issue("state".into(), None, None, now).expect("issue");
    assert!(list.take(&late, now + TTL).is_err());
    assert!(list.0.is_empty());
}

#[test]
fn abandoned_windows_never_grow_the_registry_without_bound() {
    let now = Instant::now();
    let mut list = Receipts::default();
    let first = list.issue("first".into(), None, None, now).expect("issue");
    for _ in 1..CAPACITY {
        list.issue("another".into(), None, None, now)
            .expect("issue");
    }
    let fresh = list
        .issue("fresh".into(), None, None, now)
        .expect("bounded");
    assert_eq!(list.0.len(), CAPACITY);
    assert!(list.take(&first, now).is_err());
    assert!(
        list.take(&fresh, now)
            .expect("latest")
            .matches("fresh", now)
    );
    list.issue("after".into(), None, None, now + TTL)
        .expect("pruned");
    assert_eq!(list.0.len(), 1);
}
