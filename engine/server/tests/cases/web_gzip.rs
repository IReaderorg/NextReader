use super::{BASE64, HttpResponse, ServerConfig, send, start_with_challenge};
use base64::Engine as _;
use nextreader_source_host::runtime::sha256_hex;
use std::fs;

fn request(
    server: &nextreader_server::RunningServer,
    method: &str,
    path: &str,
    extra: &str,
) -> HttpResponse {
    let addr = server.addr;
    send(
        addr,
        format!("{method} {path} HTTP/1.1\r\nHost: {addr}\r\n{extra}\r\n").as_bytes(),
    )
}

#[test]
fn web_gzip_negotiates_only_verified_public_assets_and_recovers_without_a_restart() {
    let scope = tempfile::tempdir().expect("scope");
    let web = scope.path().join("web");
    let cache = scope.path().join("encoded");
    fs::create_dir(&web).expect("web");
    fs::create_dir(&cache).expect("cache");
    let mut config = ServerConfig::new(scope.path().join("data"));
    config.bind = "127.0.0.1:0".into();
    config.web_root = Some(web.clone());
    config.web_gzip_dir = Some(cache.clone());
    let server = start_with_challenge(config, None).expect("loopback server");

    let raw = b"const view = 1;\n".repeat(128);
    // Python gzip.compress(raw, compresslevel=6, mtime=0) from the build tool.
    let encoded = BASE64
        .decode("H4sIAAAAAAAA/0vOzysuUSjLTC1XsFUwtOZKHuWP8kf5o/xR/ih/lM813PkAxaGCVAAIAAA=")
        .expect("gzip fixture");
    let mut record = format!(
        "nextreader.web.gzip.v1 {} {}\n",
        sha256_hex(&raw),
        sha256_hex(&encoded)
    )
    .into_bytes();
    record.extend_from_slice(&encoded);
    let source = web.join("main.dart.js");
    let file = cache.join("main.dart.js.nrgz");
    fs::write(&source, &raw).expect("public script");
    let get = |extra| request(&server, "GET", "/main.dart.js", extra);
    let accept = "Accept-Encoding: br, GZIP\r\n";
    assert_eq!(get(accept).body, raw);
    fs::write(&file, &record).expect("variant");

    for header in [
        accept,
        "Accept-Encoding: *\r\n",
        "Accept-Encoding: br\r\nAccept-Encoding: gzip; q=0.8\r\n",
    ] {
        let response = get(header);
        assert_eq!(response.status, 200);
        assert_eq!(response.header("Content-Encoding"), Some("gzip"));
        assert_eq!(response.header("Cache-Control"), Some("no-store"));
        assert_eq!(response.header("Vary"), Some("Origin, Accept-Encoding"));
        assert_eq!(
            response.header("Content-Type"),
            Some("text/javascript; charset=utf-8")
        );
        assert_eq!(response.body, encoded);
    }
    let head = request(&server, "HEAD", "/main.dart.js", accept);
    assert_eq!(head.status, 200);
    assert!(head.body.is_empty());
    assert_eq!(head.header("Content-Encoding"), Some("gzip"));
    assert_eq!(
        head.header("Content-Length"),
        Some(encoded.len().to_string().as_str())
    );
    for header in [
        "",
        "Accept-Encoding: br\r\n",
        "Accept-Encoding: gzip;q=0,*\r\n",
        "Accept-Encoding: gzip;q=0.5, identity;q=0.9\r\n",
        "Accept-Encoding: gzip;q=broken\r\n",
        "Accept-Encoding: gzip\r\nAuthorization: synthetic\r\n",
        "Accept-Encoding: gzip\r\nCookie: synthetic\r\n",
        "Accept-Encoding: gzip\r\nRange: bytes=0-10\r\n",
        "Accept-Encoding: gzip\r\nCache-Control: no-transform\r\n",
    ] {
        let response = get(header);
        assert_eq!(response.status, 200);
        assert_eq!(response.body, raw);
        assert_eq!(response.header("Vary"), Some("Origin, Accept-Encoding"));
        assert_eq!(response.header("Content-Encoding"), None);
    }
    assert_eq!(
        get("Accept-Encoding: identity;q=0, gzip;q=0\r\n").status,
        406
    );
    for path in ["/main.dart.js?test", "/%6dain.dart.js", "/health"] {
        let response = request(&server, "GET", path, accept);
        assert_eq!(response.status, 200);
        assert_eq!(response.header("Content-Encoding"), None);
    }
    let addr = server.addr;
    let rpc = send(addr, format!("POST /rpc HTTP/1.1\r\nHost: {addr}\r\n{accept}Content-Type: application/json\r\nContent-Length: 2\r\n\r\n{{}}").as_bytes());
    assert_eq!(rpc.header("Content-Encoding"), None);
    assert_eq!(rpc.header("Vary"), Some("Origin"));
    // MIME comes from the requested asset, independently of its test payload.
    let renderer = web.join("canvaskit/chromium");
    fs::create_dir_all(&renderer).expect("renderer");
    fs::write(renderer.join("canvaskit.wasm"), &raw).expect("synthetic renderer bytes");
    fs::write(
        cache.join("canvaskit-chromium-canvaskit.wasm.nrgz"),
        &record,
    )
    .expect("renderer variant");
    let wasm = request(&server, "GET", "/canvaskit/chromium/canvaskit.wasm", accept);
    assert_eq!(wasm.header("Content-Type"), Some("application/wasm"));
    assert_eq!(wasm.body, encoded);
    for name in ["index.html", "personal.js", "book.json", "download.wasm"] {
        fs::write(web.join(name), &raw).expect("extra file");
        fs::write(cache.join(format!("{name}.nrgz")), &record).expect("extra variant");
        let response = request(&server, "GET", &format!("/{name}"), accept);
        assert_eq!(response.body, raw);
        assert_eq!(response.header("Content-Encoding"), None);
    }
    assert_eq!(
        request(&server, "GET", "/main.dart.js.nrgz", accept).status,
        404
    );
    let changed = b"const view = 2;\n".repeat(128);
    fs::write(&source, &changed).expect("same-length edit");
    assert_eq!(get(accept).body, changed);
    assert_eq!(get("Accept-Encoding: gzip, identity;q=0\r\n").status, 406);
    fs::write(&source, &raw).expect("restore");
    fs::write(&file, &record[..record.len() - 1]).expect("incomplete");
    assert_eq!(get(accept).body, raw);
    fs::write(&file, &record).expect("repaired");
    assert_eq!(get(accept).body, encoded);
    fs::remove_file(&file).expect("removed");
    assert_eq!(get(accept).body, raw);
}
