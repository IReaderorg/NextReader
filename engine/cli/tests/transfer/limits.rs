use super::Library;

#[test]
fn shelf_and_book_info_can_read_an_exportable_title_in_both_modes() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        lib.put("Evening.txt", "A small ship crossed the harbor.");
        lib.call(&["import", "Evening.txt"], 0);
        let title = "海".repeat(5460);
        let update = |author: &str| {
            rusqlite::Connection::open(lib.db())
                .expect("fixture")
                .execute("UPDATE books SET title=?1, author=?2", [&title, author])
                .expect("title");
        };
        update("1234");
        let page = lib.call(&["library", "list"], 0);
        assert_eq!(page["items"][0]["title"], title);
        assert_eq!(lib.call(&["book", "info", "1"], 0)["title"], title);
        lib.call(&["export", "--book", "1", "--dry-run"], 0);
        update("12345");
        for args in [
            &["library", "list"][..],
            &["book", "info", "1"],
            &["export", "--book", "1", "--dry-run"],
        ] {
            assert_eq!(lib.call(args, 2)["code"], "limit");
        }
    }
}

#[test]
fn archive_limits_survive_the_local_and_loopback_terminal_boundaries() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        // A gzip member containing only a 1025-byte header length. The
        // portable format caps this record at 1024 before reading its body.
        let mut bytes = b"NextReader\x1a\x01".to_vec();
        bytes.extend([
            31, 139, 8, 0, 0, 0, 0, 0, 2, 255, 99, 100, 97, 96, 0, 0, 165, 16, 241, 158, 4, 0, 0, 0,
        ]);
        lib.put("large.nrb", bytes);
        for action in ["inspect", "preview"] {
            assert_eq!(
                lib.call(&["backup", action, "large.nrb"], 2)["code"],
                "limit",
                "{action} remote={remote}"
            );
        }
        assert!(!lib.db().exists());
    }
}

#[test]
fn bad_database_fields_cannot_publish_an_unrestorable_backup() {
    for remote in [false, true] {
        let lib = Library::new(remote);
        lib.put("Private book.txt", "A small ship crossed the harbor.");
        lib.call(&["import", "Private book.txt"], 0);
        let write = |sql: &str| {
            rusqlite::Connection::open(lib.db())
                .expect("fixture")
                .execute(sql, [])
                .expect("oversized fixture field");
        };
        write("UPDATE books SET cover=zeroblob(8*1024*1024+1)");
        assert_eq!(lib.call(&["backup", "create"], 2)["code"], "limit");
        assert!(!lib.work.path().join("backup.nrb").exists());
        lib.call(&["backup", "create", "--no-covers", "-o", "small.nrb"], 0);
        assert!(lib.work.path().join("small.nrb").is_file());
        write("UPDATE chapters SET body=CAST(zeroblob(33*1024*1024+1) AS TEXT)");
        assert_eq!(
            lib.call(&["backup", "create", "--no-covers"], 2)["code"],
            "limit"
        );
        assert!(!lib.work.path().join("backup.nrb").exists());
    }
}
