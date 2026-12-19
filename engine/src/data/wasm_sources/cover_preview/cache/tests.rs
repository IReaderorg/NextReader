use super::*;

#[test]
fn abandoning_an_owner_releases_its_slot_and_wakes_dependents() {
    let cache = Cache::default();
    let job = Arc::new(Job {
        key: key(42),
        result: OnceLock::new(),
    });
    {
        let mut client = cache.admit().expect("capacity");
        cache.lock().jobs.push_back(job.clone());
        client.owner = Some(job.clone());
    }
    assert_eq!(job.result.get(), Some(&Err(UNAVAILABLE)));
    let state = cache.lock();
    assert!(state.jobs.is_empty());
    assert_eq!(state.clients, 0);
}

fn key(id: usize) -> Key {
    Key {
        library: "library".into(),
        source: "source".into(),
        session: id.to_string(),
    }
}

#[test]
fn separate_item_and_byte_limits_evict_least_recently_used_without_extending_expiry() {
    let now = Instant::now();
    let mut state = State::default();
    let small: Arc<[u8]> = Arc::from([1]);
    for id in 0..MAX_ENTRIES {
        state.keep(key(id), small.clone(), now);
    }
    assert!(state.get(&key(0), now).is_some());
    state.keep(key(MAX_ENTRIES), small, now + Duration::from_secs(1));
    assert_eq!(state.ready.len(), 48);
    assert!(state.get(&key(1), now).is_none());
    assert!(state.get(&key(0), now).is_some());
    assert!(state.get(&key(0), now + LIFETIME).is_none());
    assert_eq!(state.ready.len(), 1);
    let big: Arc<[u8]> = Arc::from(vec![1; MAX_THUMBNAIL]);
    for id in 0..5 {
        state.keep(key(id), big.clone(), now);
    }
    assert_eq!(state.ready.len(), 4);
    assert!(state.get(&key(0), now).is_none());
    assert!(state.get(&key(1), now).is_some());
}

impl Cache {
    pub(in crate::data::wasm_sources::cover_preview) fn wait_for_clients(
        &self,
        count: usize,
    ) -> bool {
        let (state, _) = self
            .changed
            .wait_timeout_while(self.lock(), Duration::from_secs(5), |state| {
                state.clients != count
            })
            .expect("wait for registered requests");
        state.clients == count
    }
}
