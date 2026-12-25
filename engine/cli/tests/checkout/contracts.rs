//! Run the actual checkout entry point on a tiny hand-authored contract.
use super::{Checkout, Command, Path, Value, fs};

impl Checkout {
    fn contracts(&self, work: &str, options: &[&str], code: i32) -> Value {
        let mut args = vec![work, "--project", self.project.to_str().expect("project")];
        args.extend_from_slice(options);
        self.tool("contracts", &args, code)
    }

    pub(super) fn contract_fixture(&self) {
        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tool");
        fs::create_dir_all(self.project.join("tool/contract_audit")).expect("tool folder");
        for name in [
            "dev.py",
            "contracts.py",
            "owned_files.py",
            "contract_audit/__init__.py",
            "contract_audit/bindings.py",
            "contract_audit/clients.py",
            "contract_audit/evolution.py",
            "contract_audit/rust.py",
            "contract_audit/sources.py",
        ] {
            fs::copy(source.join(name), self.project.join("tool").join(name)).expect("owned tool");
        }
        for (path, text) in [
            (
                "engine/src/api.rs",
                "pub fn list_books(db: String) -> Result<u32, String> { count(db) }",
            ),
            (
                "engine/server/src/rpc.rs",
                r#"pub fn dispatch(method: &str) {
                match method { "list_books" => encode(api::list_books(db())?), _ => Err("denied") }
}"#,
            ),
            (
                "app/lib/features/library.dart",
                "import '../bridge/api_client.dart' as app;\nread() => app.listBooks(db: db);",
            ),
            (
                "app/lib/bridge/http/http_api.dart",
                "Future<int> listBooks({required String db}) async => httpApiClient.call('list_books', {});",
            ),
            ("app/flutter_rust_bridge.yaml", "rust_input: crate::api"),
            (
                "tool/gen_http_models.py",
                "SOURCES = []\nraise AssertionError('private-string')",
            ),
            ("engine/Cargo.toml", "flutter_rust_bridge = \"=2.13.0\""),
            ("app/pubspec.yaml", "flutter_rust_bridge: 2.13.0"),
        ] {
            let target = self.project.join(path);
            fs::create_dir_all(target.parent().expect("parent")).expect("fixture parent");
            fs::write(target, text).expect("fixture input");
        }
    }

    pub(super) fn baseline_tree(&self) -> String {
        let git = |args: &[&str]| {
            let mut command = Command::new("git");
            command
                .current_dir(&self.project)
                .env_clear()
                .env("PATH", std::env::var_os("PATH").expect("path"))
                .args(["-c", "core.autocrlf=false"])
                .args(args);
            #[cfg(windows)]
            command.env(
                "SystemRoot",
                std::env::var_os("SystemRoot").expect("system"),
            );
            let output = command.output().expect("Git fixture");
            assert!(output.status.success());
            String::from_utf8(output.stdout)
                .expect("ASCII tree")
                .trim()
                .to_owned()
        };
        git(&["init", "--quiet"]);
        git(&["add", "."]);
        git(&["write-tree"])
    }
}

#[test]
fn explicit_checkout_preserves_dynamic_checks_and_detects_breaking_changes() {
    let c = Checkout::new();
    c.contract_fixture();
    let report = c.contracts("verify", &[], 0);
    assert_eq!(report["transport"], "inProcessRpc");
    assert!(report["checks"].as_u64().expect("dynamic comparisons") >= 6);
    assert_eq!(report["audit"]["counts"]["rust"], 1);
    let matrix = c.contracts("coverage", &[], 0);
    assert_eq!(matrix["matrix"][0]["feature"], "library");
    assert_eq!(matrix["matrix"][0]["flutter"], 1);
    assert_eq!(matrix["freshness"], "missing");
    assert!(!c.project.join("tool/__pycache__").exists());
    let base = c.baseline_tree();
    let diff = &["--base", base.as_str()];
    assert_eq!(c.contracts("diff", diff, 0)["counts"]["changes"], 0);
    fs::write(
        c.project.join("engine/src/api.rs"),
        "pub fn list_books(db: String) -> Result<bool, String> { count(db) }",
    )
    .expect("changed operation");
    let mismatch = c.contracts("diff", diff, 9);
    assert_eq!(mismatch["code"], "contract");
    assert_eq!(mismatch["details"]["changeKinds"]["breaking"], 1);
    fs::write(c.project.join("app/lib/bridge/http/http_api.dart"), "").expect("missing adapter");
    let unavailable = c.contracts("verify", &[], 7);
    assert_eq!(unavailable["details"]["reason"], "missingFlutter");
}

#[test]
fn no_script_on_standalone_verification_dry_runs_or_unsafe_refs() {
    let c = Checkout::new();
    c.script("open('ran','w').close()");
    let report = c.tool("contracts", &["verify"], 0);
    assert_eq!(report["transport"], "inProcessRpc");
    let methods = report["methods"].as_array().expect("checked operations");
    assert_eq!(report["checks"], methods.len());
    for method in [
        "plugin_inspect",
        "plugin_import",
        "plugin_change",
        "plugin_list",
        "reader_position",
        "set_position_checked",
        "review_shelf_filing",
        "change_shelf_categories_checked",
        "unfile_shelf_checked",
        "storage_list",
        "storage_preview",
        "storage_cleanup",
        "downloads_repair",
        "recover_legacy_preview",
        "recover_legacy_checked",
    ] {
        assert!(methods.iter().any(|name| name == method), "{method}");
    }
    for action in ["verify", "coverage", "diff"] {
        assert_eq!(c.contracts(action, &["--dry-run"], 0)["dryRun"], true);
    }
    for op in ["coverage", "diff"] {
        assert_eq!(c.tool("contracts", &[op], 2)["code"], "invalid_input");
    }
    assert_eq!(
        c.contracts("diff", &["--base=--help"], 2)["code"],
        "invalid_input"
    );
    for base in [
        "0000000000000000000000000000000000000000",
        "./private-string",
        "HEAD:private-string",
        "refs/.hidden",
        "refs/../HEAD",
        "main..HEAD",
        "main//HEAD",
        "HEAD^/child",
        "HEAD@{1}",
        "A;whoami",
        "HEAD~1234567",
    ] {
        assert_eq!(
            c.contracts("diff", &["--base", base], 2)["code"],
            "invalid_input"
        );
    }
    assert_eq!(
        c.contracts("verify", &["--write"], 2)["code"],
        "invalid_input"
    );
    assert!(!c.project.join("ran").exists());
}

#[test]
fn checkout_failures_cannot_publish_checkout_supplied_strings() {
    let c = Checkout::new();
    c.script(
        r#"import json, os, sys
assert 'NEXTREADER_SECRET' not in os.environ and 'PYTHONPATH' not in os.environ
assert sys.argv[1:] == ['contracts', 'coverage', '--json']
print('private-string',file=sys.stderr)
print(json.dumps(dict(command='contracts',schemaVersion=1,operation='coverage',
    status='unavailable',reason='missingFlutter',details='private-string')))
sys.exit(7)"#,
    );
    assert_eq!(c.contracts("coverage", &[], 7)["code"], "unavailable");
    c.script(r#"print('{"command":"contracts","operation":"coverage","schemaVersion":1,"status":"ok","matrix":["private-string"]}')"#);
    assert_eq!(c.contracts("coverage", &[], 9)["code"], "contract");
}
