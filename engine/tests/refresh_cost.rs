//! Compare the refresh request shapes without a network or UI.
//! cargo test -p nextreader_engine --test refresh_cost -- --ignored --nocapture
use nextreader_engine::{
    api,
    domain::{
        linked::{LinkedChapter, LinkedDetails},
        shelf_query::MAX_PAGE,
    },
};
use std::time::{Duration, Instant};

type Identity = (u32, u32, String, String, String, String);

#[derive(Debug, Default)]
struct Run {
    read: Duration,
    json: Duration,
    bytes: usize,
    calls: usize,
    identities: Vec<Identity>,
}

impl Run {
    fn encoded<T: serde::Serialize>(&mut self, data: &T) {
        let start = Instant::now();
        self.bytes += serde_json::to_vec(data).expect("DTO").len();
        self.json += start.elapsed();
        self.calls += 1;
    }
}

fn seed(db: &str, count: u32, chapters: u32) -> Vec<u32> {
    (1..=count)
        .map(|book| {
            let base = format!("https://reader.example/book/{book}");
            let target = LinkedDetails {
                genres: None,
                publication_status: None,
                source_id: "reader:example".into(),
                book_url: base.clone(),
                title: format!("Synthetic book {book}"),
                author: "Example author".into(),
                synopsis: "A local measurement with no network access.".into(),
                chapters: (1..=chapters)
                    .map(|chapter| LinkedChapter {
                        uploaded_at_ms: None,
                        title: format!("Chapter {chapter}"),
                        url: format!("{base}/{chapter}"),
                    })
                    .collect(),
            };
            api::link_source_book(db.to_owned(), target)
                .expect("synthetic book")
                .id
        })
        .collect()
}

fn prior(db: &str, ids: &[u32]) -> Run {
    let mut run = Run::default();
    for &id in ids {
        let start = Instant::now();
        let state = api::linked_state(db.to_owned(), id)
            .expect("read links")
            .expect("linked");
        let content = api::contents(db.to_owned(), id).expect("read contents");
        run.read += start.elapsed();
        run.encoded(&state);
        run.encoded(&content);
        let d = state.details;
        run.identities.push((
            id,
            state.revision,
            d.source_id,
            d.book_url,
            d.title,
            d.author,
        ));
    }
    run
}

fn compact(db: &str, ids: &[u32]) -> Run {
    let mut run = Run::default();
    for page in ids.chunks(MAX_PAGE) {
        let start = Instant::now();
        let targets = api::refresh_targets(db.to_owned(), page.to_vec()).expect("targets");
        run.read += start.elapsed();
        run.encoded(&targets);
        for t in targets {
            run.identities.push((
                t.book_id,
                t.revision,
                t.source_id,
                t.book_url,
                t.title,
                t.author,
            ));
        }
    }
    run
}

fn report(name: &str, runs: &[Run]) {
    let mut reads: Vec<_> = runs.iter().map(|r| r.read.as_micros()).collect();
    let mut json: Vec<_> = runs.iter().map(|r| r.json.as_micros()).collect();
    reads.sort_unstable();
    json.sort_unstable();
    let mid = runs.len() / 2;
    println!(
        "{name} calls={} bytes={} read_us={} json_us={} all_read_us={reads:?} all_json_us={json:?}",
        runs[0].calls, runs[0].bytes, reads[mid], json[mid]
    );
}

#[test]
#[ignore = "explicit comparative benchmark, no timing threshold"]
fn compare_refresh_inputs() {
    for (count, chapters) in [(3, 10), (500, 100)] {
        let root = tempfile::tempdir().expect("library");
        let db = root.path().join("fixture.db").display().to_string();
        let ids = seed(&db, count, chapters);
        println!("fixture {count} books x {chapters} chapters");
        assert_eq!(prior(&db, &ids).identities, compact(&db, &ids).identities);
        let (mut old, mut new) = (Vec::new(), Vec::new());
        for i in 0..5 {
            if i % 2 == 0 {
                old.push(prior(&db, &ids));
                new.push(compact(&db, &ids));
            } else {
                new.push(compact(&db, &ids));
                old.push(prior(&db, &ids));
            }
            assert_eq!(old[i].identities, new[i].identities);
        }
        report("linked_state + contents", &old);
        report("refresh_targets", &new);
        api::release_idle_library(db);
    }
}
