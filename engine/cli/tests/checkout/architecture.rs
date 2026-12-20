//! Exercise the real architecture checker against an isolated Git tree.
use super::{Checkout, Path, Value, fs, json};

impl Checkout {
    fn architecture(&self, action: &str, options: &[&str], code: i32) -> Value {
        let mut args = vec![action, "--project", self.project.to_str().expect("project")];
        args.extend_from_slice(options);
        self.tool("architecture", &args, code)
    }

    fn architecture_fixture(&self) {
        let source = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tool");
        for name in [
            "dev.py",
            "owned_files.py",
            "build_metrics.py",
            "contract_audit/__init__.py",
            "contract_audit/sources.py",
            "l10n/import_catalog.py",
            "architecture.py",
            "architecture_dart.py",
            "architecture_graph.py",
            "architecture_history.py",
            "architecture_rules.py",
        ] {
            let path = self.project.join("tool").join(name);
            fs::create_dir_all(path.parent().expect("tool parent")).expect("tool folder");
            fs::copy(source.join(name), path).expect("owned tool");
        }
        for (path, text) in [
            (
                "engine/Cargo.toml",
                "[package]\nname=\"nextreader_engine\"\n[dependencies]\nprivate-string=\"1\"\n",
            ),
            (
                "engine/server/Cargo.toml",
                "[package]\nname=\"nextreader_server\"\n[dependencies]\nnextreader_engine={path=\"..\"}\n",
            ),
            ("app/pubspec.yaml", "dependencies:\n  private_widget: ^1\n"),
            (
                "app/lib/features/books/presentation/shelf.dart",
                "Text(context.l10n.title);",
            ),
        ] {
            let file = self.project.join(path);
            fs::create_dir_all(file.parent().expect("parent")).expect("input folder");
            fs::write(file, text).expect("fixture input");
        }
    }
}

#[test]
fn check_blocks_new_issues_and_reports_return_only_totals_and_owned_edges() {
    let c = Checkout::new();
    c.architecture_fixture();
    let base = c.baseline_tree();
    let options = &["--base", base.as_str()];
    assert_eq!(c.architecture("check", options, 0)["status"], "ok");
    fs::write(
        c.project
            .join("app/lib/features/books/presentation/shelf.dart"),
        "Text('private-string');",
    )
    .expect("changed UI");
    let issue = c.architecture("check", options, 9);
    assert_eq!(issue["code"], "architecture_regression");
    let spanish = c.architecture("check", &["--base", &base, "--locale", "es"], 9);
    assert_eq!(
        spanish["message"],
        "La revisión de arquitectura detectó errores nuevos."
    );
    assert!(
        spanish["hint"]
            .as_str()
            .expect("guidance")
            .contains("tool/architecture.py report")
    );
    let details = &issue["details"];
    assert_eq!(details["status"], "failed");
    assert_eq!(details["summary"]["blocking"], 1);
    assert_eq!(details["rules"]["dart.uiLiteral"]["new"], 1);
    assert!(details.get("dependencies").is_none());
    for operation in ["report", "dependencies"] {
        let data = c.architecture(operation, options, 0);
        assert_eq!(data["summary"], details["summary"]);
        assert_eq!(data["status"], "failed");
        assert!(data.get("findings").is_none());
        let deps = &data["dependencies"];
        assert_eq!(deps["edgeCount"], 3);
        assert_eq!(
            deps["workspace"],
            json!([{"source":"nextreader_server","target":"nextreader_engine"}])
        );
        assert!(deps.get("edges").is_none());
    }
    assert_eq!(
        c.architecture("check", &["--base", "missing-ref"], 2)["code"],
        "invalid_input"
    );
    assert!(!c.project.join("tool/__pycache__").exists());
}

#[test]
fn application_audit_failures_are_included_in_the_checkout_check() {
    let c = Checkout::new();
    c.contract_fixture();
    c.architecture_fixture();
    let base = c.baseline_tree();
    let issue = c.architecture("check", &["--base", &base], 9);
    assert!(
        issue["details"]["rules"]["contracts"]["blocking"]
            .as_u64()
            .expect("contract finding")
            > 0
    );
}

#[test]
fn invalid_options_and_dry_runs_do_not_start_the_checker() {
    let c = Checkout::new();
    c.script("open('ran','w').close()");
    for action in ["check", "report", "dependencies"] {
        assert_eq!(c.architecture(action, &["--dry-run"], 0)["dryRun"], true);
        assert_eq!(
            c.tool("architecture", &[action], 2)["code"],
            "invalid_input"
        );
    }
    for options in [
        ["--base", "HEAD:private-string"],
        ["--base", "0000000000000000000000000000000000000000"],
        ["--artifact", "private-string"],
        ["--max-bytes", "1"],
    ] {
        assert_eq!(
            c.architecture("check", &options, 2)["code"],
            "invalid_input"
        );
    }
    assert!(!c.project.join("ran").exists());
}

#[test]
fn checkout_summaries_reject_unknown_rules_and_inconsistent_totals() {
    let c = Checkout::new();
    c.script(
        r#"import json, os, sys
assert 'NEXTREADER_SECRET' not in os.environ and 'PYTHONPATH' not in os.environ
assert sys.argv[1:] == ['architecture', 'check', '--json', '--base', 'HEAD~2']
counts = dict(new=0, existing=1, resolved=0, blocking=0)
print(json.dumps(dict(command='architecture',schemaVersion=1,operation='check',
    status='ok',summary=counts,rules={'dart.boundary':counts},examples=['private-string'])))"#,
    );
    let summary = c.architecture("check", &["--base", "HEAD~2"], 0);
    assert!(summary.get("examples").is_none());
    let counts = json!({"new":0,"existing":1,"resolved":0,"blocking":0});
    for rules in [json!({"private-string":counts}), json!({})] {
        let response = json!({"command":"architecture","schemaVersion":1,"operation":"check",
            "status":"ok","summary":counts,"rules":rules});
        c.script(&format!("print('{response}')"));
        assert_eq!(c.architecture("check", &[], 9)["code"], "contract");
    }
}
