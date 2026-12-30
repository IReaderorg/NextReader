//! Uploaded names are metadata. Existing payloads, user files and the
//! original profile must survive a failed or interrupted transfer.
use super::{BASE64, TestServer, json, rpc_err, rpc_ok};
use base64::Engine as _;
use std::fs;

const LEGACY: &[u8] = b"\x0a\x16\x08\x01\x12\x02/b\x1a\x03Sky\x7a\x09\x0a\x02/c\x12\x03One";

#[test]
fn a_large_framed_upload_can_be_cancelled_before_the_rest_arrives() {
    use std::io::{Read, Write};
    use std::net::TcpStream;
    use std::time::{Duration, Instant};

    let server = TestServer::start();
    let addr = server.addr();
    let id = "7c".repeat(16);
    let metadata = json!({
        "method": "restore_backup_preview_upload",
        "params": {"name": "snapshot.backup", "operationId":id}
    })
    .to_string();
    let mut upload = TcpStream::connect(addr).expect("isolated server");
    upload
        .set_read_timeout(Some(Duration::from_secs(10)))
        .expect("timeout");
    write!(
        upload,
        "POST /rpc HTTP/1.1\r\nHost: {addr}\r\nContent-Type: application/vnd.omnira.document.v1\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        4 + metadata.len() + 132 * 1024 * 1024
    ).expect("frame");
    upload
        .write_all(&(metadata.len() as u32).to_be_bytes())
        .expect("length");
    upload.write_all(metadata.as_bytes()).expect("metadata");
    upload.write_all(LEGACY).expect("first block");
    let status = |id: &str, cancel: bool| {
        rpc_ok(
            addr,
            "restore_backup_status",
            json!({"operationId":id,"cancel":cancel}),
        )
    };
    let until = Instant::now() + Duration::from_secs(5);
    while status(&id, false) == 0 {
        assert!(Instant::now() < until, "upload did not start");
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(status(&"7d".repeat(16), true), 0);
    assert_ne!(status(&id, false), 0);
    assert_eq!(status(&id, true), 0);
    upload.write_all(&[1]).expect("wake blocked read");
    let mut response = String::new();
    upload.read_to_string(&mut response).expect("cancel reply");
    let body = response.split_once("\r\n\r\n").expect("header").1;
    let result: serde_json::Value = serde_json::from_str(body).expect("reply");
    assert_eq!(result["error"], "restore.cancelled");
    assert_eq!(status(&id, false), 0);
}

#[test]
fn framed_restore_job_rechecks_the_snapshot_and_does_not_accept_web_paths() {
    let server = TestServer::start();
    let addr = server.addr();
    let id = "ab".repeat(16);
    let upload = |method: &str, params: serde_json::Value, bytes: &[u8]| {
        let data = json!({"method":method, "params":params}).to_string();
        let mut raw = format!(
            "POST /rpc HTTP/1.1\r\nHost: {addr}\r\nContent-Type: application/vnd.omnira.document.v1\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            4 + data.len() + bytes.len()
        ).into_bytes();
        raw.extend_from_slice(&(data.len() as u32).to_be_bytes());
        raw.extend_from_slice(data.as_bytes());
        raw.extend_from_slice(bytes);
        super::send(addr, &raw).json()
    };
    let preview = "restore_backup_preview_upload";
    let apply = "restore_backup_checked_upload";
    let mut params = json!({"name":"snapshot.backup", "operationId":id});
    assert_eq!(
        upload(preview, json!({"path":"private", "operationId":id}), LEGACY)["ok"],
        false
    );
    assert_eq!(
        upload(
            preview,
            json!({"name":"snapshot.backup", "operationId":"bad"}),
            LEGACY
        )["ok"],
        false
    );
    let plan = upload(preview, params.clone(), LEGACY);
    assert_eq!(plan["result"]["report"]["added"], 1);
    params["previewId"] = plan["result"]["previewId"].clone();
    let mut changed = LEGACY.to_vec();
    *changed.last_mut().expect("fixture byte") = b'X';
    assert_eq!(
        upload(apply, params.clone(), &changed)["error"],
        "restore.stale"
    );
    assert!(!server.data_dir().join("library.sqlite3").exists());
    assert_eq!(upload(apply, params, LEGACY)["result"]["added"], 1);
    assert_eq!(
        rpc_ok(
            addr,
            "restore_backup_status",
            json!({"operationId":id,"cancel":true})
        ),
        0
    );
}

#[test]
fn web_import_never_reuses_previous_upload_slots_or_truncates_file_types() {
    let server = TestServer::start();
    let addr = server.addr();
    let old = server.data_dir().join("uploads/0");
    fs::create_dir_all(&old).expect("interrupted upload");
    let payload = old.join("Saved.txt");
    let unrelated = old.join("retained");
    fs::write(&payload, b"interrupted").expect("old payload");
    fs::write(&unrelated, b"unchanged").expect("unrelated file");
    let import = |name: &str, body: &[u8]| {
        rpc_ok(
            addr,
            "import_upload",
            json!({
                "name":name,"data":BASE64.encode(body)
            }),
        )
    };
    assert_eq!(
        import("Saved.txt", b"An evening in port.")["title"],
        "Saved"
    );
    assert_eq!(fs::read(payload).expect("old payload"), b"interrupted");
    assert_eq!(fs::read(unrelated).expect("unrelated"), b"unchanged");
    let title = "星港".repeat(42);
    let long = format!("folder/{title}.TXT");
    let book = import(&long, "潮汐。".as_bytes());
    assert_eq!(book["title"], title);
    let page = rpc_ok(addr, "read_chapter", json!({"id":book["id"],"index":0}));
    assert_eq!(page["text"], "潮汐。");
    let files = fs::read_dir(old).expect("holder").count();
    assert_eq!(files, 2);
}

#[test]
fn invalid_streams_are_rejected_without_leaving_a_library_or_filename_in_errors() {
    let server = TestServer::start();
    let root = server.data_dir();
    for data in ["", "AA", "abcde", "AA==AA==", "###="] {
        let why = rpc_err(
            server.addr(),
            "import_upload",
            json!({"name":"private-title.md","data":data}),
        );
        assert!(!why.contains("private-title") && !why.contains(root.to_string_lossy().as_ref()));
    }
    assert!(!root.join("library.sqlite3").exists());
    assert!(!root.join("uploads").exists());
}

#[test]
fn both_backup_formats_preview_without_migrating_legacy_preferences() {
    let source = TestServer::start();
    rpc_ok(
        source.addr(),
        "import_upload",
        json!({"name":"Book.txt","data":BASE64.encode(b"At sea.")}),
    );
    let archive = rpc_ok(source.addr(), "backup_library", json!({}));
    for (name, data) in [
        (format!("{}.NRB", "海".repeat(90)), archive),
        (String::from("old.gz"), json!(BASE64.encode(LEGACY))),
    ] {
        let target = TestServer::start();
        let addr = target.addr();
        let prefs = target.data_dir().join("preferences.json");
        let db = target.data_dir().join("library.sqlite3");
        let original = br#"{"example":{"type":"String","value":"synthetic"}}"#;
        fs::write(&prefs, original).expect("pending preferences");
        let preview = rpc_ok(
            addr,
            "restore_backup_upload",
            json!({"name":name,"data":data,"apply":false}),
        );
        assert_eq!(preview["added"], 1);
        assert!(!db.exists());
        assert_eq!(fs::read(&prefs).expect("pending"), original);
        let invalid = rpc_err(
            addr,
            "restore_backup_upload",
            json!({"name":name,"data":BASE64.encode(b"broken"),"apply":true}),
        );
        assert!(!invalid.contains(name.as_str()));
        assert!(!db.exists());
        assert_eq!(fs::read(&prefs).expect("pending"), original);
        let applied = rpc_ok(
            addr,
            "restore_backup_upload",
            json!({"name":name,"data":data,"apply":true}),
        );
        assert_eq!(applied, preview);
        assert!(db.exists());
        assert_eq!(
            rpc_ok(
                addr,
                "restore_backup_upload",
                json!({"name":name,"data":data,"apply":true})
            )["duplicates"],
            1
        );
    }
}

#[test]
fn legacy_path_preview_and_failed_apply_keep_the_original_profile_unchanged() {
    let server = TestServer::start();
    let prefs = server.data_dir().join("preferences.json");
    fs::write(&prefs, b"{}").expect("prior settings");
    let file = server.data_dir().join("archive.gz");
    fs::write(&file, LEGACY).expect("existing archive");
    let request = |apply| json!({"path":file,"apply":apply});
    let result = rpc_ok(server.addr(), "restore_backup", request(false));
    assert_eq!(result["added"], 1);
    fs::write(&file, b"incomplete").expect("changed archive");
    let failure = rpc_err(server.addr(), "restore_backup", request(true));
    assert!(!failure.contains("archive.gz"));
    assert_eq!(fs::read(&prefs).expect("retained"), b"{}");
    assert!(!server.data_dir().join("library.sqlite3").exists());
}

#[test]
fn legacy_text_recovery_shares_one_guard_across_path_and_upload_without_creating_a_library() {
    const FULL: &[u8] =
        b"\x0a\x24\x08\x01\x12\x02/b\x1a\x03Sky\x7a\x17\x0a\x02/c\x12\x03One\x52\x0cRiver light.";
    let server = TestServer::start();
    let addr = server.addr();
    let file = server.data_dir().join("input.pb");
    let prefs = server.data_dir().join("preferences.json");
    let db = server.data_dir().join("library.sqlite3");
    fs::write(&file, FULL).expect("fixture");
    fs::write(&prefs, b"{}").expect("pending prefs");
    let content = BASE64.encode(FULL);
    let upload = json!({"name":"input.pb","data":content});
    let preview = || rpc_ok(addr, "recover_legacy_preview_upload", upload.clone());
    let empty = preview();
    assert_eq!(empty["chapters"], 0);
    for method in [
        "recover_legacy_preview_upload",
        "recover_legacy_checked_upload",
    ] {
        let error = rpc_err(
            addr,
            method,
            json!({"name":"private.pb", "data":"###=", "previewId":empty["previewId"]}),
        );
        assert!(error.contains("restore.invalid") && !error.contains("private"));
    }
    assert_eq!(
        empty,
        rpc_ok(
            addr,
            "recover_legacy_checked",
            json!({"path":file,"previewId":empty["previewId"]})
        )
    );
    for (method, params) in [
        (
            "recover_legacy_preview_upload",
            json!({"name":"private.nrb","data":content}),
        ),
        (
            "recover_legacy_checked_upload",
            json!({"name":"private.pb","data":"bad", "previewId":"private"}),
        ),
        ("recover_legacy_checked", json!({"path":file})),
    ] {
        let error = rpc_err(addr, method, params);
        assert!(error.contains("restore.invalid") && !error.contains("private"));
    }
    assert!(!db.exists());
    assert_eq!(fs::read(&prefs).expect("preferences untouched"), b"{}");
    rpc_ok(
        addr,
        "restore_backup_upload",
        json!({"name":"metadata.pb","data":BASE64.encode(LEGACY),"apply":true}),
    );
    let plan = preview();
    assert_eq!(plan["books"], 1);
    assert_eq!(plan["chapters"], 1);
    assert_eq!(
        plan,
        rpc_ok(addr, "recover_legacy_preview", json!({"path":file}))
    );
    let apply = |id: &serde_json::Value| json!({"name":"input.pb","data":content,"previewId":id});
    assert!(
        rpc_err(
            addr,
            "recover_legacy_checked_upload",
            apply(&empty["previewId"])
        )
        .contains("restore.stale")
    );
    let mut changed = FULL.to_vec();
    *changed.last_mut().expect("last byte") = b'!';
    fs::write(&file, &changed).expect("input replaced");
    for (method, params) in [
        (
            "recover_legacy_checked",
            json!({"path":file,"previewId":plan["previewId"]}),
        ),
        (
            "recover_legacy_checked_upload",
            json!({"name":"input.pb","data":BASE64.encode(changed),"previewId":plan["previewId"]}),
        ),
    ] {
        let error = rpc_err(addr, method, params);
        assert!(error.contains("restore.stale") && !error.contains("River light"));
    }
    assert_eq!(preview(), plan);
    fs::write(&file, FULL).expect("original input");
    assert_eq!(
        rpc_ok(
            addr,
            "recover_legacy_checked_upload",
            apply(&plan["previewId"])
        ),
        plan
    );
    let stale = rpc_err(
        addr,
        "recover_legacy_checked",
        json!({"path":file,"previewId":plan["previewId"]}),
    );
    assert!(
        stale.contains("restore.stale") && !stale.contains(plan["previewId"].as_str().expect("id"))
    );
    assert_eq!(preview()["chapters"], 0);
    let text = rpc_ok(
        addr,
        "chapter_text",
        json!({"bookId":1,"index":0,"offset":0,"limit":64}),
    );
    assert_eq!(text["text"], "River light.");
}

#[test]
fn checked_upload_and_path_reject_different_inputs_or_changed_destinations() {
    let source = TestServer::start();
    rpc_ok(
        source.addr(),
        "import_upload",
        json!({"name":"One.txt","data":BASE64.encode(b"At sea.")}),
    );
    let archive = rpc_ok(source.addr(), "backup_library", json!({}));
    for (name, data) in [
        ("private.nrb", archive),
        ("private.gz", json!(BASE64.encode(LEGACY))),
    ] {
        let target = TestServer::start();
        let addr = target.addr();
        let prefs = target.data_dir().join("preferences.json");
        let db = target.data_dir().join("library.sqlite3");
        fs::write(&prefs, b"{}").expect("pending prefs");
        let file = target.data_dir().join(name);
        fs::write(
            &file,
            BASE64.decode(data.as_str().expect("data")).expect("input"),
        )
        .expect("write fixture");
        let plan = rpc_ok(
            addr,
            "restore_backup_preview_upload",
            json!({"name":name,"data":data}),
        );
        assert_eq!(plan["report"]["added"], 1);
        assert_eq!(
            plan,
            rpc_ok(addr, "restore_backup_preview", json!({"path":file}))
        );
        let wrong = rpc_err(
            addr,
            "restore_backup_checked_upload",
            json!({"name":name,"data":data,"previewId":"0".repeat(64)}),
        );
        assert!(wrong.contains("restore.stale") && !wrong.contains(name));
        let malformed = rpc_err(
            addr,
            "restore_backup_checked",
            json!({"path":file,"previewId":"private data"}),
        );
        assert!(!malformed.contains("private"));
        assert!(!db.exists());
        assert_eq!(fs::read(&prefs).expect("no migration"), b"{}");
        let saved = rpc_ok(
            addr,
            "restore_backup_checked_upload",
            json!({"name":name,"data":data,"previewId":plan["previewId"]}),
        );
        assert_eq!(saved, plan["report"]);
        let stale = rpc_err(
            addr,
            "restore_backup_checked",
            json!({"path":file,"previewId":plan["previewId"]}),
        );
        assert!(stale.contains("restore.stale"));
        assert!(!stale.contains(plan["previewId"].as_str().expect("id")));
        let fresh = rpc_ok(addr, "restore_backup_preview", json!({"path":file}));
        assert_eq!(
            rpc_ok(
                addr,
                "restore_backup_checked",
                json!({"path":file,"previewId":fresh["previewId"]})
            ),
            fresh["report"]
        );
    }
}
