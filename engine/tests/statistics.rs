use nextreader_engine::{
    api,
    data::restore::{RestoreNotice, RestoreNoticeKind},
    data::statistics::open,
    domain::{
        Chapter,
        statistics::{
            ReadingGoals, ReadingSession, reading_statistics, record_reading,
            reset_reading_statistics, save_reading_goals,
        },
    },
};

const MONDAY: u32 = 19_723; // 2024-01-01

#[test]
fn profile_counts_a_decade_of_reading_without_expanding_the_chart_or_counting_replays() {
    let (_tmp, db, _) = fixture();
    // Two visits to each completed chapter, one visual and one narrated.
    // Numeric history remains after the book has been removed.
    rusqlite::Connection::open(&db)
        .expect("history")
        .execute(
            "WITH RECURSIVE days(n) AS (
                VALUES(0) UNION ALL SELECT n+1 FROM days WHERE n<3649
             ), modes(kind,elapsed) AS (VALUES(0,1800000),(1,600000))
             INSERT INTO reading_sessions(session_id,book_key,ordinal,day,elapsed_ms,listening,words)
             SELECT printf('profile-session-%06d-%d',n,kind),zeroblob(32),n,?1-n,elapsed,kind,1000
             FROM days CROSS JOIN modes",
            [MONDAY],
        )
        .expect("two sessions per day");
    let stats = api::reading_statistics(db, MONDAY).expect("ten years");
    assert_eq!(stats.days.len(), 365);
    assert_eq!(
        (stats.active_days, stats.sessions, stats.chapters),
        (3650, 7300, 3650)
    );
    let profile = stats.insights.expect("profile");
    assert_eq!((profile.xp, profile.level), (329_000, 5));
    assert_eq!(profile.unlocked_badges, 10);
    assert_eq!(
        (profile.visual_percent, profile.listening_percent),
        (75, 25)
    );
    assert_eq!(
        (
            profile.average_daily_seconds,
            profile.average_session_seconds
        ),
        (2400, 1200)
    );
    assert!(serde_json::to_vec(&profile).expect("wire profile").len() < 2048);
}

#[test]
fn reading_insights_follow_replayed_checkpoints_and_reset_in_one_result() {
    let (_tmp, db, id) = fixture();
    let goals = ReadingGoals {
        daily_minutes: 10,
        ..Default::default()
    };
    api::set_reading_goals(db.clone(), goals.clone()).expect("goals");
    let visit = reading(id, 1, MONDAY, 70_000, 1.0);
    assert!(api::record_reading(db.clone(), visit.clone()).expect("visit"));
    assert!(!api::record_reading(db.clone(), visit).expect("replay"));
    let report = || {
        serde_json::to_value(api::reading_statistics(db.clone(), MONDAY).expect("statistics"))
            .expect("wire statistics")
    };
    let result = report();
    let profile = &result["insights"];
    assert_eq!(profile["xp"], 62);
    assert_eq!(profile["rank"], "apprentice");
    assert_eq!(profile["buddy"], "minutesLeft");
    assert_eq!(profile["remainingMinutes"], 9);
    assert_eq!(profile["visualSeconds"], 70);
    assert_eq!(profile["averageDailySeconds"], 70);
    assert_eq!(profile["unlockedBadges"], 1);
    assert_eq!(profile["badges"][0]["id"], "first_chapter");
    assert_eq!(profile["badges"][0]["unlocked"], true);
    assert_eq!(profile["badges"][0]["unit"], "chapter");
    assert!(profile["badges"][0].get("title").is_none());
    api::clear_reading_statistics(db.clone()).expect("reset");
    let cleared = report();
    assert_eq!(cleared["insights"]["xp"], 0);
    assert_eq!(cleared["insights"]["buddy"], "start");
    assert_eq!(cleared["insights"]["unlockedBadges"], 0);
    assert_eq!(cleared["goals"]["dailyMinutes"], 10);
}

fn fixture() -> (tempfile::TempDir, String, u32) {
    let folder = tempfile::tempdir().expect("workspace");
    let db = folder.path().join("reader.db").display().to_string();
    let id = seed(&db, "Harbour");
    (folder, db, id)
}

fn seed(db: &str, title: &str) -> u32 {
    api::save_book(
        db.into(),
        title.into(),
        "A. Rivers".into(),
        vec![
            Chapter {
                title: "Opening".into(),
                text: "one two three four five six seven eight nine ten".into(),
            },
            Chapter {
                title: "End".into(),
                text: "A ship sailed far away.".into(),
            },
        ],
    )
    .expect("book")
    .id
}

fn reading(book_id: u32, key: u32, day: u32, elapsed_ms: u32, progress: f64) -> ReadingSession {
    ReadingSession {
        local_hour: None,
        session_id: format!("test-session-{key:08}"),
        book_id,
        index: 0,
        day,
        elapsed_ms,
        progress,
        listening: false,
    }
}

#[test]
fn checkpoints_are_cumulative_and_chapter_and_final_book_credit_are_counted_once() {
    let (_tmp, db, id) = fixture();
    let mut repo = open(&db).expect("open");
    let today = MONDAY;
    let goals = ReadingGoals {
        daily_minutes: 15,
        weekly_minutes: 120,
        monthly_minutes: 600,
    };
    save_reading_goals(&mut repo, goals.clone()).expect("goals");
    let initial = reading_statistics(&mut repo, today).expect("new");
    assert_eq!(initial.goals, goals);
    assert_eq!(
        (
            initial.total_seconds,
            initial.current_streak,
            initial.sessions
        ),
        (0, 0, 0)
    );
    assert_eq!(initial.last_day, None);
    assert!(!record_reading(&mut repo, reading(id, 1, today, 4999, 1.0)).expect("too short"));
    assert!(record_reading(&mut repo, reading(id, 1, today, 60000, 0.79)).expect("start"));
    assert_eq!(
        reading_statistics(&mut repo, today)
            .expect("incomplete")
            .chapters,
        0
    );
    let update = reading(id, 1, today, 90000, 0.8);
    assert!(record_reading(&mut repo, update.clone()).expect("update"));
    assert!(!record_reading(&mut repo, update).expect("retry"));
    assert!(!record_reading(&mut repo, reading(id, 1, today, 80000, 1.0)).expect("stale"));
    assert!(record_reading(&mut repo, reading(id, 2, today, 30000, 1.0)).expect("reread"));
    let mut end = reading(id, 3, today, 60000, 1.0);
    end.index = 1;
    end.listening = true;
    record_reading(&mut repo, end.clone()).expect("ending");
    end.session_id = "second-ending-session".into();
    record_reading(&mut repo, end).expect("heard again");
    let mut reopened = open(&db).expect("reopen");
    let stats = reading_statistics(&mut reopened, today).expect("stats");
    assert_eq!(
        (
            stats.today,
            stats.total_seconds,
            stats.today_seconds,
            stats.listening_seconds
        ),
        (today, 240, 240, 120)
    );
    assert_eq!((stats.sessions, stats.chapters, stats.books), (4, 2, 1));
    assert_eq!((stats.words, stats.words_per_minute), (13, 3));
    assert_eq!(
        (
            stats.active_days,
            stats.current_streak,
            stats.longest_streak,
            stats.last_day
        ),
        (1, 1, 1, Some(today))
    );
    assert_eq!(stats.days.len(), 365);
    let last = stats.days.last().expect("today");
    assert_eq!(
        (
            last.day,
            last.seconds,
            last.listening_seconds,
            last.sessions,
            last.chapters,
            last.books
        ),
        (today, 240, 120, 4, 2, 1)
    );
    api::clear_history(db.clone(), None).expect("history is independent");
    assert_eq!(
        reading_statistics(&mut reopened, today).expect("kept"),
        stats
    );
    api::remove_book(db.clone(), id).expect("remove");
    assert_eq!(
        reading_statistics(&mut reopened, today).expect("history retained"),
        stats
    );
    reset_reading_statistics(&mut reopened).expect("clear");
    assert_eq!(
        reading_statistics(&mut reopened, today).expect("empty"),
        initial
    );
}

#[test]
fn streaks_tolerate_today_only_and_periods_follow_true_calendar_boundaries() {
    let (_tmp, db, id) = fixture();
    let mut repo = open(&db).expect("open");
    let march = MONDAY + 60; // Friday 2024-03-01 after leap day
    let durations = [
        (march - 366, 15000),
        (march - 6, 60000),
        (march - 5, 60000),
        (march - 4, 70000),
        (march - 2, 90000),
        (march - 1, 110000),
        (march, 130000),
        (march + 5, 180000),
    ];
    for (key, (day, ms)) in durations.into_iter().enumerate().rev() {
        record_reading(&mut repo, reading(id, key as u32, day, ms, 0.1)).expect("history");
    }
    let now = reading_statistics(&mut repo, march).expect("current");
    assert_eq!(
        (
            now.total_seconds,
            now.today_seconds,
            now.week_seconds,
            now.month_seconds
        ),
        (535, 130, 400, 130)
    );
    assert_eq!(
        (now.active_days, now.longest_streak, now.current_streak),
        (7, 3, 3)
    );
    assert_eq!(now.days.first().expect("window").day, march - 364);
    assert_eq!(now.days.iter().filter(|row| row.sessions > 0).count(), 6);
    assert_eq!(
        reading_statistics(&mut repo, march + 1)
            .expect("yesterday")
            .current_streak,
        3
    );
    let missed = reading_statistics(&mut repo, march + 3).expect("next Monday");
    assert_eq!(
        (
            missed.current_streak,
            missed.longest_streak,
            missed.week_seconds
        ),
        (0, 3, 0)
    );
    assert_eq!(
        reading_statistics(&mut repo, march + 5)
            .expect("another week")
            .current_streak,
        1
    );
    let beginning = reading_statistics(&mut repo, 0).expect("Unix epoch");
    assert_eq!(beginning.days.len(), 1);
    assert!(reading_statistics(&mut repo, u32::MAX).is_err());
}

#[test]
fn earlier_chapter_credit_arriving_late_moves_the_completion_to_its_original_day() {
    let (_tmp, db, id) = fixture();
    let mut repo = open(&db).expect("open");
    for day in [MONDAY + 1, MONDAY] {
        let mut end = reading(id, day, day, 35000, 1.0);
        end.index = 1;
        record_reading(&mut repo, end).expect("detached checkpoint");
    }
    let first = reading_statistics(&mut repo, MONDAY).expect("first day");
    assert_eq!((first.chapters, first.books, first.words), (1, 1, 5));
    let next = reading_statistics(&mut repo, MONDAY + 1).expect("second day");
    let last = next.days.last().expect("day");
    assert_eq!(
        (
            next.chapters,
            next.books,
            next.words,
            last.chapters,
            last.books
        ),
        (1, 1, 5, 0, 0)
    );
}

#[test]
fn invalid_or_conflicting_checkpoints_do_not_change_time_or_goals() {
    let (_tmp, db, id) = fixture();
    let mut repo = open(&db).expect("open");
    let a = reading(id, 1, MONDAY, 10_000, 0.2);
    record_reading(&mut repo, a.clone()).expect("start");
    let before = reading_statistics(&mut repo, MONDAY + 1).expect("initial");
    for session in [
        ReadingSession {
            day: MONDAY + 1,
            ..a.clone()
        },
        ReadingSession {
            index: 1,
            ..a.clone()
        },
        ReadingSession {
            book_id: seed(&db, "Elsewhere"),
            ..a.clone()
        },
        ReadingSession {
            listening: true,
            ..a.clone()
        },
        ReadingSession {
            local_hour: None,
            session_id: "short".into(),
            ..a.clone()
        },
        ReadingSession {
            local_hour: None,
            session_id: "one session with spaces".into(),
            ..a.clone()
        },
        ReadingSession {
            index: 10_000,
            ..reading(id, 2, MONDAY, 10_000, 0.5)
        },
        ReadingSession {
            elapsed_ms: 90_000_001,
            ..a.clone()
        },
        reading(id, 2, MONDAY, 89_990_001, 0.1),
        reading(id, 2, MONDAY, 10000, f64::NAN),
        reading(id, 2, MONDAY, 10000, 1.1),
        reading(id, 2, u32::MAX, 10000, 1.0),
    ] {
        assert!(record_reading(&mut repo, session).is_err());
    }
    for (daily_minutes, weekly_minutes, monthly_minutes) in
        [(1441, 1, 1), (1, 10_081, 1), (1, 1, 44_641)]
    {
        assert!(
            save_reading_goals(
                &mut repo,
                ReadingGoals {
                    daily_minutes,
                    weekly_minutes,
                    monthly_minutes
                }
            )
            .is_err()
        );
    }
    assert_eq!(
        reading_statistics(&mut repo, MONDAY + 1).expect("stable"),
        before
    );
}

#[test]
fn competing_writers_keep_the_highest_checkpoint() {
    let (_tmp, db, id) = fixture();
    let gate = std::sync::Arc::new(std::sync::Barrier::new(4));
    let mut threads = Vec::new();
    for ms in [90_000, 10_000, 90_000, 80_000] {
        let db = db.clone();
        let gate = gate.clone();
        threads.push(std::thread::spawn(move || {
            gate.wait();
            let mut repo = open(&db).expect("open");
            record_reading(&mut repo, reading(id, 1, MONDAY, ms, 1.0)).expect("checkpoint")
        }));
    }
    for thread in threads {
        thread.join().expect("writer");
    }
    let totals = reading_statistics(&mut open(&db).expect("reopen"), MONDAY).expect("totals");
    assert_eq!(
        (totals.total_seconds, totals.chapters, totals.sessions),
        (90, 1, 1)
    );
}

fn backup_file(folder: &tempfile::TempDir, db: &str, name: &str) -> String {
    let path = folder.path().join(name);
    let bytes = nextreader_engine::data::backup::export(db).expect("export");
    std::fs::write(&path, bytes).expect("archive");
    path.display().to_string()
}

#[test]
fn review_then_restore_sessions_once_with_local_goals_winning_and_longest_checkpoint_preserved() {
    use nextreader_engine::data::backup::restore;
    let (folder, db, id) = fixture();
    let mut src = open(&db).expect("open");
    let dst = folder.path().join("other.db").display().to_string();
    let goals = ReadingGoals {
        daily_minutes: 20,
        weekly_minutes: 200,
        monthly_minutes: 800,
    };
    save_reading_goals(&mut src, goals.clone()).expect("goals");
    record_reading(&mut src, reading(id, 1, MONDAY, 10_000, 0.5)).expect("start");
    let first = backup_file(&folder, &db, "first.nrb");
    let expected = reading_statistics(&mut src, MONDAY).expect("before");
    let review = restore(&dst, &first, false).expect("review");
    assert!(!std::path::Path::new(&dst).exists());
    assert_eq!(review.added, 1);
    assert!(
        review
            .warnings
            .iter()
            .any(|m| m.kind == RestoreNoticeKind::ReadingSessions)
    );
    let saved = restore(&dst, &first, true).expect("apply");
    assert_eq!(review.warnings, saved.warnings);
    let mut target = open(&dst).expect("target");
    assert_eq!(
        reading_statistics(&mut target, MONDAY).expect("restored"),
        expected
    );
    save_reading_goals(&mut target, ReadingGoals::default()).expect("local goals disabled");
    record_reading(&mut src, reading(id, 1, MONDAY, 80_000, 1.0)).expect("checkpoint");
    record_reading(&mut src, reading(id, 2, MONDAY, 30_000, 1.0)).expect("extra session");
    let second = backup_file(&folder, &db, "second.nrb");
    let update = restore(&dst, &second, false).expect("review update");
    assert_eq!((update.added, update.duplicates), (0, 1));
    assert!(
        update
            .warnings
            .iter()
            .any(|m| m.kind == RestoreNoticeKind::ReadingSessions && m.count == 2)
    );
    assert_eq!(
        reading_statistics(&mut target, MONDAY)
            .expect("no mutation")
            .total_seconds,
        10
    );
    restore(&dst, &second, true).expect("merge");
    restore(&dst, &first, true).expect("stale retry");
    restore(&dst, &second, true).expect("duplicate");
    // The local goal changes both the settings and the reading prompt.
    // Recompute the reference snapshot with those goals after exporting.
    save_reading_goals(&mut src, ReadingGoals::default()).expect("match local goals");
    let revised = reading_statistics(&mut src, MONDAY).expect("current source");
    assert_eq!(
        revised.insights.as_ref().expect("profile").buddy,
        nextreader_engine::domain::statistics::ReadingPrompt::ContinueStreak
    );
    assert_eq!(
        reading_statistics(&mut target, MONDAY).expect("merged once"),
        revised
    );
}

#[test]
fn deleting_a_book_preserves_only_numeric_activity_and_still_restores_without_books() {
    use nextreader_engine::data::backup::restore;
    use std::io::Read;
    let (folder, db, id) = fixture();
    let mut src = open(&db).expect("open");
    record_reading(&mut src, reading(id, 1, MONDAY, 10_000, 1.0)).expect("activity");
    api::remove_book(db.clone(), id).expect("remove");
    let archive = backup_file(&folder, &db, "statistics.nrb");
    let bytes = std::fs::read(&archive).expect("read");
    assert_eq!(&bytes[..12], b"NextReader\x1a\x05");
    let mut raw = Vec::new();
    flate2::read::GzDecoder::new(&bytes[12..])
        .read_to_end(&mut raw)
        .expect("frames");
    let frames = String::from_utf8_lossy(&raw);
    assert!(
        !frames.contains("Harbour") && !frames.contains("one two") && !frames.contains("Rivers")
    );
    let dst = folder.path().join("other.db").display().to_string();
    let review = restore(&dst, &archive, false).expect("preview");
    assert_eq!((review.added, review.duplicates), (0, 0));
    assert!(
        review
            .warnings
            .iter()
            .any(|text| text.kind == RestoreNoticeKind::ReadingSessions && text.count == 1)
    );
    let saved = restore(&dst, &archive, true).expect("restore");
    assert_eq!(review.warnings, saved.warnings);
    assert!(api::list_books(dst.clone()).expect("no shelf").is_empty());
    let mut target = open(&dst).expect("open");
    assert_eq!(
        reading_statistics(&mut target, MONDAY).expect("restored"),
        reading_statistics(&mut src, MONDAY).expect("before")
    );
    let new_id = seed(&dst, "Harbour");
    record_reading(&mut target, reading(new_id, 2, MONDAY, 20000, 1.0)).expect("read again");
    let totals = reading_statistics(&mut target, MONDAY).expect("totals");
    assert_eq!((totals.sessions, totals.chapters, totals.words), (2, 1, 10));
}

#[test]
fn a_late_session_failure_rolls_back_books_goals_and_checkpoints_and_can_retry() {
    use nextreader_engine::data::backup::restore;
    let (folder, db, id) = fixture();
    let mut src = open(&db).expect("open");
    save_reading_goals(
        &mut src,
        ReadingGoals {
            daily_minutes: 30,
            ..Default::default()
        },
    )
    .expect("goals");
    for key in 1..=2 {
        record_reading(&mut src, reading(id, key, MONDAY, 10_000, 1.0)).expect("session");
    }
    let archive = backup_file(&folder, &db, "late.nrb");
    let dst = folder.path().join("other.db").display().to_string();
    let mut target = open(&dst).expect("open");
    let conn = rusqlite::Connection::open(&dst).expect("SQLite");
    conn.execute_batch(
        "CREATE TRIGGER fail_session BEFORE INSERT ON reading_sessions
        WHEN NEW.session_id='test-session-00000002' BEGIN SELECT RAISE(ABORT,'failure'); END",
    )
    .expect("trigger");
    assert!(restore(&dst, &archive, true).is_err());
    assert!(
        api::list_books(dst.clone())
            .expect("rollback shelf")
            .is_empty()
    );
    let totals = reading_statistics(&mut target, MONDAY).expect("rollback activity");
    assert_eq!((totals.sessions, totals.goals.daily_minutes), (0, 0));
    conn.execute_batch("DROP TRIGGER fail_session")
        .expect("remove trigger");
    restore(&dst, &archive, true).expect("retry");
    assert_eq!(
        reading_statistics(&mut target, MONDAY).expect("restored"),
        reading_statistics(&mut src, MONDAY).expect("before")
    );
}

#[test]
fn unavailable_chapters_are_excluded_and_source_replacement_keeps_completion_credit() {
    use nextreader_engine::{
        data::backup::restore,
        domain::{
            linked::{LinkedChapter, LinkedDetails},
            migration::MigrationDraft,
        },
    };
    let folder = tempfile::tempdir().expect("workspace");
    let db = folder.path().join("linked.db").display().to_string();
    let details = |name: &str| LinkedDetails {
        genres: None,
        publication_status: None,
        source_id: format!("provider-{name}"),
        book_url: format!("https://{name}.example/book"),
        title: "Book".into(),
        author: "A".into(),
        synopsis: "".into(),
        chapters: vec![LinkedChapter {
            uploaded_at_ms: None,
            title: "Ending".into(),
            url: format!("https://{name}.example/end"),
        }],
    };
    let id = api::link_source_book(db.clone(), details("one"))
        .expect("link")
        .id;
    let mut repo = open(&db).expect("open");
    assert!(record_reading(&mut repo, reading(id, 1, MONDAY, 30000, 1.0)).is_err());
    api::store_download(
        db.clone(),
        id,
        "https://one.example/end".into(),
        "A light wind.".into(),
    )
    .expect("text");
    record_reading(&mut repo, reading(id, 1, MONDAY, 30000, 1.0)).expect("before");
    let draft = MigrationDraft {
        book_id: id,
        target: details("two"),
        choices: vec![],
    };
    let review = api::preview_migration(db.clone(), draft.clone()).expect("preview");
    api::apply_migration(db.clone(), draft, review.token).expect("move");
    record_reading(&mut repo, reading(id, 2, MONDAY + 1, 30000, 1.0)).expect("after");
    let totals = reading_statistics(&mut repo, MONDAY + 1).expect("totals");
    assert_eq!(
        (totals.words, totals.books, totals.chapters, totals.sessions),
        (3, 1, 1, 2)
    );
    let archive = backup_file(&folder, &db, "moved.nrb");
    let dst = folder.path().join("other.db").display().to_string();
    seed(&dst, "Elsewhere");
    restore(&dst, &archive, true).expect("restore");
    let target_id = api::list_books(dst.clone())
        .expect("list")
        .iter()
        .find(|book| book.title == "Book")
        .expect("imported")
        .id;
    assert_ne!(id, target_id);
    let mut target = open(&dst).expect("target");
    record_reading(&mut target, reading(target_id, 3, MONDAY + 2, 30000, 1.0)).expect("reread");
    let restored = reading_statistics(&mut target, MONDAY + 2).expect("restored");
    assert_eq!(
        (
            restored.words,
            restored.books,
            restored.chapters,
            restored.sessions
        ),
        (3, 1, 1, 3)
    );
}

#[test]
fn malformed_session_frames_and_unsupported_headers_are_rejected_before_opening_a_database() {
    use flate2::{Compression, read::GzDecoder, write::GzEncoder};
    use nextreader_engine::data::backup::{export, restore};
    use std::io::{Read, Write};
    let (folder, db, id) = fixture();
    let mut repo = open(&db).expect("open");
    record_reading(&mut repo, reading(id, 1, MONDAY, 10000, 1.0)).expect("session");
    api::remove_book(db.clone(), id).expect("remove");
    let bytes = export(&db).expect("export");
    let mut raw = Vec::new();
    GzDecoder::new(&bytes[12..])
        .read_to_end(&mut raw)
        .expect("decode");
    assert_eq!(&raw[..6], [2, 0, 0, 0, 0x20, 1]);
    let mut duplicated = raw.clone();
    duplicated[5] = 2;
    duplicated.extend_from_slice(&raw[6..]);
    let mut invalid_id = raw.clone();
    let start = invalid_id
        .windows(12)
        .position(|s| s == b"test-session")
        .expect("id");
    invalid_id[start] = b' ';
    let mut huge_record = raw.clone();
    huge_record[6..10].copy_from_slice(&257u32.to_le_bytes());
    let too_many = vec![4, 0, 0, 0, 0x20, 0x91, 0xa1, 0x0f]; // Session count = 250001
    let path = folder.path().join("bad.nrb").display().to_string();
    let dst = folder.path().join("unused.db").display().to_string();
    for (version, frames) in [
        (4, raw),
        (5, invalid_id),
        (5, duplicated),
        (5, huge_record),
        (5, too_many),
    ] {
        let mut magic = bytes[..12].to_vec();
        magic[11] = version;
        let mut zip = GzEncoder::new(magic, Compression::fast());
        zip.write_all(&frames).expect("write");
        std::fs::write(&path, zip.finish().expect("finish")).expect("archive");
        assert!(restore(&dst, &path, false).is_err());
        assert!(restore(&dst, &path, true).is_err());
        assert!(!std::path::Path::new(&dst).exists());
    }
}

#[test]
fn duplicate_session_ids_never_cross_books_and_conflicting_merge_reverts_everything() {
    use nextreader_engine::data::backup::restore;
    let (folder, db, id) = fixture();
    let mut src = open(&db).expect("open");
    record_reading(&mut src, reading(id, 1, MONDAY, 12000, 1.0)).expect("session");
    let file = backup_file(&folder, &db, "collision.nrb");
    let dst = folder.path().join("other.db").display().to_string();
    let other_id = seed(&dst, "Other book");
    let mut target = open(&dst).expect("open");
    record_reading(&mut target, reading(other_id, 1, MONDAY, 10000, 1.0)).expect("local session");
    let before = reading_statistics(&mut target, MONDAY).expect("before");
    for apply in [false, true] {
        assert!(
            restore(&dst, &file, apply)
                .expect_err("conflict")
                .contains("session identifier")
        );
        assert_eq!(api::list_books(dst.clone()).expect("shelf").len(), 1);
        assert_eq!(
            reading_statistics(&mut target, MONDAY).expect("stable"),
            before
        );
    }
}

#[test]
fn a_newer_chapter_in_an_existing_linked_book_remains_portable_if_destination_toc_is_shorter() {
    use nextreader_engine::{
        data::backup::restore,
        domain::linked::{LinkedChapter, LinkedDetails},
    };
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let db = path("source.db");
    let dst = path("earlier.db");
    let book = |count: u32| LinkedDetails {
        genres: None,
        publication_status: None,
        source_id: "library".into(),
        book_url: "https://online.example/book".into(),
        title: "Novel".into(),
        author: "A".into(),
        synopsis: "".into(),
        chapters: (0..count)
            .map(|i| LinkedChapter {
                uploaded_at_ms: None,
                title: i.to_string(),
                url: format!("https://online.example/{i}"),
            })
            .collect(),
    };
    let id = api::link_source_book(db.clone(), book(2))
        .expect("current")
        .id;
    api::store_download(
        db.clone(),
        id,
        "https://online.example/1".into(),
        "Last passage.".into(),
    )
    .expect("text");
    let mut session = reading(id, 1, MONDAY, 30_000, 1.0);
    session.index = 1;
    record_reading(&mut open(&db).expect("open"), session).expect("new chapter");
    let first = backup_file(&folder, &db, "new.nrb");
    api::link_source_book(dst.clone(), book(1)).expect("older");
    let review = restore(&dst, &first, true).expect("merge into older book");
    assert_eq!((review.duplicates, review.added), (1, 0));
    assert_eq!(
        api::list_books(dst.clone()).expect("shelf")[0].chapter_count,
        1
    );
    let second = backup_file(&folder, &dst, "older.nrb");
    let restored = path("final.db");
    restore(&restored, &second, true).expect("read the new backup");
    let totals = reading_statistics(&mut open(&restored).expect("open"), MONDAY).expect("summary");
    assert_eq!((totals.sessions, totals.books, totals.chapters), (1, 1, 1));
}

fn linked_reading(db: &str, order: [&str; 3], index: u32, key: u32, elapsed: u32) -> u32 {
    use nextreader_engine::domain::linked::{LinkedChapter, LinkedDetails};
    let details = LinkedDetails {
        genres: None,
        publication_status: None,
        source_id: "fixture".into(),
        book_url: "https://first.example/book".into(),
        title: "Repeated".into(),
        author: "Fixture".into(),
        synopsis: String::new(),
        chapters: order
            .iter()
            .map(|code| LinkedChapter {
                uploaded_at_ms: None,
                url: format!("https://first.example/{code}"),
                title: "Same chapter".into(),
            })
            .collect(),
    };
    let url = details.chapters[index as usize].url.clone();
    let id = api::link_source_book(db.into(), details).expect("link").id;
    api::store_download(db.into(), id, url, "One two three four five.".into()).expect("text");
    let mut visit = reading(id, key, MONDAY, elapsed, 1.0);
    visit.index = index;
    api::record_reading(db.into(), visit).expect("checkpoint");
    id
}

#[test]
fn restored_sessions_count_distinct_chapter_keys_after_reordering_and_replay() {
    for (incoming, expected) in [(0, 2), (1, 1)] {
        let folder = tempfile::tempdir().expect("workspace");
        let path = |name: &str| folder.path().join(name).display().to_string();
        let src = path("source.db");
        let dst = path("destination.db");
        linked_reading(&src, ["b", "a", "c"], incoming, 2, 60_000);
        let id = linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
        api::bookmark(dst.clone(), id, 0, true).expect("bookmark");
        api::set_position(dst.clone(), id, 0, 0.42).expect("position");
        let archive = backup_file(&folder, &src, "incoming.nrb");
        for _ in 0..2 {
            let preview =
                api::restore_backup_preview(dst.clone(), archive.clone()).expect("review");
            assert_eq!(preview.report.duplicates, 1);
            let saved =
                api::restore_backup_checked(dst.clone(), archive.clone(), preview.preview_id)
                    .expect("merge");
            assert_eq!(saved.warnings, preview.report.warnings);
            let stats = api::reading_statistics(dst.clone(), MONDAY).expect("summary");
            assert_eq!((stats.sessions, stats.total_seconds), (2, 120));
            assert_eq!((stats.chapters, stats.words), (expected, expected * 5));
            assert!(api::contents(dst.clone(), id).expect("index")[0].bookmarked);
            assert_eq!(
                api::list_books(dst.clone()).expect("shelf")[0].progress,
                0.42
            );
        }
        let merged = backup_file(&folder, &dst, "merged.nrb");
        let fresh = path("fresh.db");
        nextreader_engine::data::backup::restore(&fresh, &merged, true).expect("reopen");
        let stats = api::reading_statistics(fresh, MONDAY).expect("restored");
        assert_eq!((stats.chapters, stats.words), (expected, expected * 5));
    }
}

#[test]
fn reordered_session_checkpoints_require_the_same_chapter_key() {
    use nextreader_engine::data::backup::restore;
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    let different = path("different.db");
    linked_reading(&different, ["b", "a", "c"], 0, 1, 120_000);
    let conflict = backup_file(&folder, &different, "different.nrb");
    for apply in [false, true] {
        assert!(
            restore(&dst, &conflict, apply)
                .expect_err("same number, different chapter")
                .contains("session identifier")
        );
    }
    let before = api::reading_statistics(dst.clone(), MONDAY).expect("unchanged");
    assert_eq!(before.total_seconds, 60);
    let same = path("same.db");
    linked_reading(&same, ["b", "a", "c"], 1, 1, 120_000);
    let next = backup_file(&folder, &same, "same.nrb");
    let plan = restore(&dst, &next, false).expect("same key, different number");
    assert_eq!(
        restore(&dst, &next, true).expect("update").warnings,
        plan.warnings
    );
    let after = api::reading_statistics(dst, MONDAY).expect("extended");
    assert_eq!(
        (after.sessions, after.total_seconds, after.chapters),
        (1, 120, 1)
    );
}

#[test]
fn an_unmatched_chapter_cannot_extend_an_attached_checkpoint() {
    use nextreader_engine::data::backup::restore;
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    let incoming = |name: &str, session_id| {
        let src = path(&format!("{name}.db"));
        linked_reading(&src, ["d", "a", "c"], 0, session_id, 120_000);
        backup_file(&folder, &src, &format!("{name}.nrb"))
    };
    let conflict = incoming("conflict", 1);
    for apply in [false, true] {
        assert!(
            restore(&dst, &conflict, apply)
                .expect_err("no matching chapter URL for this session")
                .contains("session identifier")
        );
        let before = api::reading_statistics(dst.clone(), MONDAY).expect("unchanged");
        assert_eq!((before.sessions, before.total_seconds), (1, 60));
    }

    // A separate visit can still contribute its time once without attaching to /a.
    let other = incoming("other", 2);
    for _ in 0..2 {
        restore(&dst, &other, true).expect("numeric activity");
    }
    let after = api::reading_statistics(dst.clone(), MONDAY).expect("replay");
    assert_eq!((after.sessions, after.total_seconds), (2, 180));
    let detached: u32 = rusqlite::Connection::open(dst)
        .expect("fixture")
        .query_row(
            "SELECT count(*) FROM reading_sessions WHERE book_id IS NULL",
            [],
            |row| row.get(0),
        )
        .expect("detached");
    assert_eq!(detached, 1);
}

#[test]
fn detached_history_counts_keys_across_reorder_replay_and_transfer() {
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    for (name, order, index, key) in [
        ("initial", ["d", "a", "c"], 0, 2),
        ("moved", ["a", "d", "c"], 1, 3),
    ] {
        let src = path(&format!("{name}.db"));
        linked_reading(&src, order, index, key, 60_000);
        let archive = backup_file(&folder, &src, &format!("{name}.nrb"));
        for _ in 0..2 {
            merge_history(&dst, &archive);
            let stats = api::reading_statistics(dst.clone(), MONDAY).expect("summary");
            assert_eq!((stats.sessions, stats.total_seconds), (key, key * 60));
            assert_eq!((stats.chapters, stats.words), (2, 10));
        }
    }
    let merged = backup_file(&folder, &dst, "merged.nrb");
    let fresh = path("fresh.db");
    for _ in 0..2 {
        merge_history(&fresh, &merged);
        let stats = api::reading_statistics(fresh.clone(), MONDAY).expect("transferred");
        assert_eq!((stats.sessions, stats.total_seconds), (3, 180));
        assert_eq!((stats.chapters, stats.words), (2, 10));
    }
}

fn merge_history(db: &str, file: &str) {
    let plan = api::restore_backup_preview(db.into(), file.into()).expect("review");
    let report =
        api::restore_backup_checked(db.into(), file.into(), plan.preview_id).expect("merge");
    assert_eq!(report.warnings, plan.report.warnings);
}

#[test]
fn detached_history_does_not_suppress_the_first_local_completion() {
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    let id = linked_reading(&dst, ["a", "b", "c"], 1, 1, 60_000);
    let src = path("remote.db");
    linked_reading(&src, ["d", "a", "c"], 0, 2, 60_000);
    merge_history(&dst, &backup_file(&folder, &src, "incoming.nrb"));
    api::store_download(
        dst.clone(),
        id,
        "https://first.example/a".into(),
        "One two.".into(),
    )
    .expect("local text");
    api::record_reading(dst.clone(), reading(id, 3, MONDAY, 60_000, 1.0)).expect("read /a");
    let stats = api::reading_statistics(dst, MONDAY).expect("summary");
    assert_eq!((stats.sessions, stats.total_seconds), (3, 180));
    assert_eq!((stats.chapters, stats.words), (3, 12));
}

#[test]
fn detached_history_rejects_another_or_unprovable_key_for_the_same_session() {
    use nextreader_engine::data::backup::restore;
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    linked_reading(&dst, ["a", "b", "c"], 1, 1, 60_000);
    let src = path("remote.db");
    linked_reading(&src, ["d", "a", "c"], 0, 2, 60_000);
    merge_history(&dst, &backup_file(&folder, &src, "initial.nrb"));
    for code in ["e", "a", "unknown"] {
        let other = path(&format!("{code}.db"));
        if code == "unknown" {
            // Model a pre-upgrade numeric row with no recoverable source or chapter.
            drop(open(&other).expect("empty library"));
            let key: Vec<u8> = rusqlite::Connection::open(&src)
                .expect("source")
                .query_row("SELECT book_key FROM reading_sessions", [], |row| {
                    row.get(0)
                })
                .expect("book identity");
            let numeric = reading(1, 2, MONDAY, 120_000, 1.0);
            rusqlite::Connection::open(&other).expect("fixture").execute(
                "INSERT INTO reading_sessions(session_id,book_key,ordinal,day,elapsed_ms,listening,words)
                 VALUES(?,?,0,?,?,0,5)",
                rusqlite::params![numeric.session_id,key,numeric.day,numeric.elapsed_ms]
            ).expect("old numeric row");
        } else {
            linked_reading(&other, [code, "b", "c"], 0, 2, 120_000);
        }
        let archive = backup_file(&folder, &other, &format!("{code}.nrb"));
        if code == "unknown" {
            assert_eq!(
                &std::fs::read(&archive).expect("old format")[..12],
                b"NextReader\x1a\x05"
            );
        }
        for apply in [false, true] {
            assert!(
                restore(&dst, &archive, apply)
                    .expect_err("cannot prove this is /d")
                    .contains("session identifier")
            );
            let stats = api::reading_statistics(dst.clone(), MONDAY).expect("unchanged");
            assert_eq!((stats.sessions, stats.total_seconds), (2, 120));
        }
    }
}

#[test]
fn detached_history_extends_the_same_key_once_despite_an_ordinal_change() {
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    linked_reading(&dst, ["a", "b", "c"], 2, 1, 60_000);
    let old = path("old.db");
    linked_reading(&old, ["d", "a", "c"], 0, 2, 60_000);
    let latest = path("latest.db");
    linked_reading(&latest, ["a", "d", "c"], 1, 2, 120_000);
    let first = backup_file(&folder, &old, "first.nrb");
    let second = backup_file(&folder, &latest, "second.nrb");
    for archive in [&first, &second, &first, &second] {
        merge_history(&dst, archive);
    }
    let stats = api::reading_statistics(dst, MONDAY).expect("longest checkpoint");
    assert_eq!((stats.sessions, stats.total_seconds), (2, 180));
    assert_eq!((stats.chapters, stats.words), (2, 10));
}

#[test]
fn detached_history_attaches_at_the_exact_new_slot_and_accepts_a_live_checkpoint() {
    use nextreader_engine::domain::linked::LinkedChapter;
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    let id = linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    let src = path("remote.db");
    linked_reading(&src, ["d", "a", "c"], 0, 2, 60_000);
    let original = backup_file(&folder, &src, "remote.nrb");
    merge_history(&dst, &original);
    let detached = backup_file(&folder, &dst, "detached.nrb");

    // The local provider adds /d at position 3. No new history has been imported.
    let mut details = api::linked_book(dst.clone(), id)
        .expect("lookup")
        .expect("linked");
    let url = "https://first.example/d".to_owned();
    details.chapters.push(LinkedChapter {
        uploaded_at_ms: None,
        url: url.clone(),
        title: "Same chapter".into(),
    });
    assert_eq!(
        api::link_source_book(dst.clone(), details)
            .expect("append")
            .id,
        id
    );
    api::store_download(dst.clone(), id, url, "One two three four five.".into()).expect("text");

    // Another device already has /d at position 1 and receives only the merged archive.
    let other = path("other.db");
    let other_id = linked_reading(&other, ["a", "d", "c"], 1, 3, 60_000);
    merge_history(&other, &detached);
    for (db, book, index, sessions) in [(dst, id, 3, 2), (other, other_id, 1, 3)] {
        let mut next = reading(book, 2, MONDAY, 120_000, 1.0);
        next.index = index;
        api::record_reading(db.clone(), next).expect("continue the same visit to /d");
        for archive in [&original, &detached] {
            merge_history(&db, archive);
            let stats = api::reading_statistics(db.clone(), MONDAY).expect("replay");
            assert_eq!(
                (stats.sessions, stats.total_seconds),
                (sessions, (sessions + 1) * 60)
            );
            assert_eq!((stats.chapters, stats.words), (2, 10));
        }
    }
}

#[test]
fn detached_history_upgrades_only_on_apply_and_detects_changed_identity() {
    use nextreader_engine::data::sqlite::evict_path;
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    let id = linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    evict_path(&dst);
    let conn = rusqlite::Connection::open(&dst).expect("fixture");
    conn.execute_batch("DROP TABLE IF EXISTS reading_pending_chapters; PRAGMA user_version=24;")
        .expect("old schema");
    let src = path("source.db");
    linked_reading(&src, ["d", "a", "c"], 0, 2, 60_000);
    let archive = backup_file(&folder, &src, "incoming.nrb");
    let version = || {
        conn.query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("schema")
    };
    let plan = api::restore_backup_preview(dst.clone(), archive.clone()).expect("review");
    assert_eq!(version(), 24);
    api::restore_backup_checked(dst.clone(), archive.clone(), plan.preview_id).expect("apply");
    assert_eq!(version(), nextreader_engine::data::sqlite::SCHEMA_VERSION);
    let plan = api::restore_backup_preview(dst.clone(), archive.clone()).expect("replay");
    assert_eq!(
        conn.execute(
            "UPDATE reading_pending_chapters SET identity=? WHERE book_id=?",
            rusqlite::params![vec![42u8; 32], id]
        )
        .expect("replace identity only"),
        1
    );
    assert_eq!(
        api::restore_backup_checked(dst.clone(), archive, plan.preview_id).expect_err("new review"),
        "restore.stale"
    );
    let stats = api::reading_statistics(dst, MONDAY).expect("unchanged");
    assert_eq!((stats.sessions, stats.total_seconds), (2, 120));
}

#[test]
fn detached_history_promotion_and_link_append_roll_back_together() {
    use nextreader_engine::domain::linked::LinkedChapter;
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    let id = linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    let src = path("source.db");
    linked_reading(&src, ["d", "a", "c"], 0, 2, 60_000);
    let archive = backup_file(&folder, &src, "incoming.nrb");
    merge_history(&dst, &archive);
    let mut details = api::linked_book(dst.clone(), id)
        .expect("lookup")
        .expect("linked");
    details.chapters.push(LinkedChapter {
        uploaded_at_ms: None,
        url: "https://first.example/d".into(),
        title: "Same chapter".into(),
    });
    let conn = rusqlite::Connection::open(&dst).expect("writer");
    conn.execute_batch(
        "CREATE TRIGGER stop_promote BEFORE UPDATE OF book_id ON reading_sessions
       WHEN old.book_id IS NULL BEGIN SELECT RAISE(ABORT,'test'); END;",
    )
    .expect("insert failure");
    assert!(api::link_source_book(dst.clone(), details.clone()).is_err());
    assert_eq!(api::contents(dst.clone(), id).expect("rollback").len(), 3);
    assert_eq!(
        conn.query_row("SELECT count(*) FROM reading_pending_chapters", [], |row| {
            row.get::<_, u32>(0)
        })
        .expect("pending"),
        1
    );
    conn.execute_batch("DROP TRIGGER stop_promote")
        .expect("retry");
    api::link_source_book(dst.clone(), details).expect("append");
    merge_history(&dst, &archive);
    assert_eq!(api::contents(dst.clone(), id).expect("retry").len(), 4);
    assert_eq!(
        conn.query_row("SELECT count(*) FROM reading_pending_chapters", [], |row| {
            row.get::<_, u32>(0)
        })
        .expect("attached"),
        0
    );
    let stats = api::reading_statistics(dst, MONDAY).expect("summary");
    assert_eq!(
        (stats.sessions, stats.chapters, stats.total_seconds),
        (2, 2, 120)
    );
}

#[test]
fn detached_history_explicit_removal_drops_pending_identity_and_keeps_numeric_activity() {
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    let id = linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    let src = path("source.db");
    linked_reading(&src, ["d", "a", "c"], 0, 2, 60_000);
    merge_history(&dst, &backup_file(&folder, &src, "incoming.nrb"));
    assert_eq!(
        &api::backup_library(dst.clone()).expect("pending")[..12],
        b"NextReader\x1a\x0f"
    );
    api::remove_book(dst.clone(), id).expect("forget identity");
    let removed = backup_file(&folder, &dst, "removed.nrb");
    assert_eq!(
        &std::fs::read(&removed).expect("old numeric format")[..12],
        b"NextReader\x1a\x05"
    );
    let other = path("empty.db");
    merge_history(&other, &removed);
    assert!(api::list_books(other.clone()).expect("empty").is_empty());
    let stats = api::reading_statistics(other.clone(), MONDAY).expect("numeric");
    assert_eq!((stats.sessions, stats.total_seconds), (2, 120));
    for db in [&dst, &other] {
        let book = linked_reading(db, ["a", "d", "c"], 1, 3, 60_000);
        let mut next = reading(book, 2, MONDAY, 120_000, 1.0);
        next.index = 1;
        assert!(api::record_reading(db.clone(), next).is_err());
        let stats = api::reading_statistics(db.clone(), MONDAY).expect("separate");
        assert_eq!((stats.sessions, stats.total_seconds), (3, 180));
    }
}

#[test]
fn detached_history_requires_its_version_and_bounded_scoped_identity() {
    use flate2::{Compression, read::GzDecoder, write::GzEncoder};
    use nextreader_engine::data::backup::restore;
    use std::io::{Read, Write};
    let folder = tempfile::tempdir().expect("workspace");
    let path = |name: &str| folder.path().join(name).display().to_string();
    let dst = path("local.db");
    linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    let src = path("source.db");
    linked_reading(&src, ["d", "a", "c"], 0, 2, 60_000);
    // Keep this corruption test on the original v5/v13 boundary. A
    // post-upgrade catalog timestamp would require v15 in both archives.
    for db in [&src, &dst] {
        rusqlite::Connection::open(db)
            .expect("test library")
            .execute("UPDATE books SET last_updated=0", [])
            .expect("simulate a pre-27 source link");
    }
    let mut plain = api::backup_library(src.clone()).expect("linked");
    assert_eq!(&plain[..12], b"NextReader\x1a\x05");
    merge_history(&dst, &backup_file(&folder, &src, "incoming.nrb"));
    let bytes = api::backup_library(dst).expect("pending");
    assert_eq!(&bytes[..12], b"NextReader\x1a\x0d");
    let mut frames = Vec::new();
    GzDecoder::new(&bytes[12..])
        .read_to_end(&mut frames)
        .expect("frames");
    let id = reading(1, 2, MONDAY, 60_000, 1.0).session_id;
    let start = frames
        .windows(id.len())
        .position(|w| w == id.as_bytes())
        .expect("record")
        - 6;
    let len = u32::from_le_bytes(frames[start..start + 4].try_into().expect("size"));
    let end = start + 4 + len as usize;
    // The last field in the nested session is tag 10, exactly one digest.
    assert_eq!(&frames[end - 34..end - 32], [0x52, 32]);
    let encode = |raw: &[u8]| {
        let mut zip = GzEncoder::new(bytes[..12].to_vec(), Compression::fast());
        zip.write_all(raw).expect("write");
        zip.finish().expect("finish")
    };
    let mut short = frames.clone();
    short[start..start + 4].copy_from_slice(&(len - 1).to_le_bytes());
    short[end - 33] = 31;
    short.remove(end - 1);
    let mut unscoped = frames.clone();
    let pointer = start + 6 + id.len() + 34;
    assert_eq!(&unscoped[pointer..pointer + 2], [0x1a, 32]);
    unscoped[pointer] = 0x62; // unknown field, no owner digest
    let mut downgraded = bytes.clone();
    downgraded[11] = 5;
    plain[11] = 13;
    let bad = path("bad.nrb");
    let unused = path("unused.db");
    for data in [plain, downgraded, encode(&short), encode(&unscoped)] {
        std::fs::write(&bad, data).expect("malformed fixture");
        for apply in [false, true] {
            assert!(restore(&unused, &bad, apply).is_err());
            assert!(!std::path::Path::new(&unused).exists());
        }
    }
}

#[test]
fn replacing_a_link_invalidates_an_approved_session_merge() {
    let folder = tempfile::tempdir().expect("workspace");
    let src = folder.path().join("source.db").display().to_string();
    let dst = folder.path().join("target.db").display().to_string();
    linked_reading(&src, ["b", "a", "c"], 0, 2, 60_000);
    let id = linked_reading(&dst, ["a", "b", "c"], 0, 1, 60_000);
    let archive = backup_file(&folder, &src, "incoming.nrb");
    let preview = api::restore_backup_preview(dst.clone(), archive.clone()).expect("review");
    rusqlite::Connection::open(&dst)
        .expect("writer")
        .execute(
            "UPDATE linked_chapters SET chapter_url='https://first.example/d'
             WHERE book_id=? AND ordinal=1",
            [id],
        )
        .expect("replacement");
    assert_eq!(
        api::restore_backup_checked(dst.clone(), archive, preview.preview_id)
            .expect_err("new review"),
        "restore.stale"
    );
    let stats = api::reading_statistics(dst, MONDAY).expect("preserved");
    assert_eq!((stats.sessions, stats.total_seconds), (1, 60));
}

#[test]
fn goals_only_preview_does_not_upgrade_a_v6_library_or_invent_time_from_history() {
    use nextreader_engine::data::backup::restore;
    let (folder, db, id) = fixture();
    api::set_position(db.clone(), id, 1, 0.95).expect("existing history");
    let previous = rusqlite::Connection::open(&db).expect("SQLite");
    previous
        .execute_batch(
            "DROP TABLE reading_sessions;DROP TABLE reading_goals;PRAGMA user_version=6;",
        )
        .expect("v6 fixture");
    let version = || {
        previous
            .query_row("PRAGMA user_version", [], |r| r.get::<_, u32>(0))
            .expect("version")
    };
    let src = folder.path().join("empty.db").display().to_string();
    let goals = ReadingGoals {
        daily_minutes: 15,
        weekly_minutes: 100,
        monthly_minutes: 400,
    };
    save_reading_goals(&mut open(&src).expect("open"), goals.clone()).expect("goals");
    let archive = backup_file(&folder, &src, "goals.nrb");
    let preview = restore(&db, &archive, false).expect("preview");
    assert_eq!(preview.added, 0);
    assert_eq!(
        preview.warnings,
        [RestoreNotice {
            kind: RestoreNoticeKind::ImportGoals,
            count: 0
        }]
    );
    assert_eq!(version(), 6);
    restore(&db, &archive, true).expect("apply");
    assert_eq!(version(), nextreader_engine::data::sqlite::SCHEMA_VERSION);
    let stats = reading_statistics(&mut open(&db).expect("open"), MONDAY).expect("summary");
    assert_eq!(stats.goals, goals);
    assert_eq!(
        (
            stats.total_seconds,
            stats.chapters,
            stats.books,
            stats.active_days
        ),
        (0, 0, 0, 0)
    );
    let saved = api::list_books(db).expect("shelf").remove(0);
    assert_eq!((saved.chapter, saved.progress), (1, 0.95));
}

#[test]
fn a_single_word_requires_actual_word_progress_before_completion() {
    let (_tmp, db, _id) = fixture();
    let book = api::save_book(
        db.clone(),
        "Short".into(),
        "A".into(),
        vec![Chapter {
            title: "Only".into(),
            text: "Fin".into(),
        }],
    )
    .expect("short text");
    let mut repo = open(&db).expect("open");
    record_reading(&mut repo, reading(book.id, 1, MONDAY, 5000, 0.8)).expect("partial");
    let partial = reading_statistics(&mut repo, MONDAY).expect("partial");
    assert_eq!((partial.words, partial.chapters, partial.books), (0, 0, 0));
    record_reading(&mut repo, reading(book.id, 1, MONDAY, 6000, 1.0)).expect("finished");
    let full = reading_statistics(&mut repo, MONDAY).expect("complete");
    assert_eq!((full.words, full.chapters, full.books), (1, 1, 1));
}
