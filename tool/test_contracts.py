"""Synthetic, headless application contracts. Never read a generated binding."""
import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

if __package__:
    from . import contracts
else:
    import contracts


API = "engine/src/api.rs"
DOMAIN = "engine/src/domain/mod.rs"
RPC = "engine/server/src/rpc.rs"
TERMINAL = "engine/server/src/rpc/terminal.rs"
DART = "app/lib/bridge/http/http_api.dart"
GENERATOR = "tool/gen_http_models.py"
STAMP = "tool/contract_inputs.json"

FUNCTION = """
pub fn list_books(db: String, book_id: Option<u32>) -> Result<Vec<Book>, String> {
    load(db, book_id)
}
"""
MODELS = """
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Book {
    pub id: u32,
    pub status: Status,
    #[serde(default)]
    pub last_page: Option<u32>,
}
#[derive(Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Status {
    #[default]
    Reading,
    OnHold,
}
"""
ROUTE = """
pub fn dispatch(method: &str) {
    match method {
        "list_books" => encode(api::list_books(db(), opt_u32(params, "bookId")?)?),
        _ => Err("platform.unavailable".into()),
    }
}
"""
ADAPTER = """
Future<List<Book>> listBooks({
  required String db,
  int? bookId,
}) async => _many(await httpApiClient.call('list_books', {
  'bookId': bookId,
}), Book.fromJson);
"""


class ContractChecks(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.write(API, FUNCTION)
        self.write(DOMAIN, MODELS)
        self.write(RPC, ROUTE)
        self.write(TERMINAL, """
pub fn terminal(method: &str) {
    match method {
        "list_books" => dispatch(state, method, params),
        _ => Err("platform.unavailable".into()),
    }
}
""")
        self.write(DART, ADAPTER)
        self.write("app/lib/features/library/data/loader.dart",
                   "import '../../../bridge/api_client.dart' as app;\n"
                   "load() => app.listBooks(db: db);")
        self.write("engine/cli/src/catalog.rs", 'fn read() { ctx.rpc("list_books", json!({})) }')
        self.write("engine/tests/library.rs", '#[test]\nfn list() { api::list_books(db(),None); }')
        self.write("engine/server/tests/server.rs", 'fn test(){ request("list_books"); }')
        self.write(GENERATOR, 'SOURCES = [GENERATED / "domain.dart"]\n')
        self.write("app/flutter_rust_bridge.yaml", "rust_input: crate::api\n")
        self.write("engine/Cargo.toml", 'flutter_rust_bridge = { version = "=2.13.0" }\n')
        self.write("app/pubspec.yaml", "  flutter_rust_bridge: 2.13.0\n")

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def baseline(self):
        def git(*args):
            return subprocess.check_output(
                ["git", "-c", "core.autocrlf=false", *args], cwd=self.root,
                text=True, stderr=subprocess.PIPE,
            ).strip()
        git("init", "--quiet")
        git("add", ".")
        return git("write-tree")

    def result(self, operation="verify", **options):
        body = contracts.report(self.root, operation, **options)
        self.assertNotIn(str(self.root), json.dumps(body))
        self.assertEqual(body["version"], 1)
        self.assertEqual(body["operation"], operation)
        self.assertEqual(body["ok"], body["counts"]["errors"] == 0)
        return body

    def failure(self, code, **options):
        body = self.result(**options)
        self.assertFalse(body["ok"], body)
        self.assertIn(code, {i["code"] for i in body["issues"]})
        return body

    def checkout(self, *args, exit=0):
        stream = io.StringIO()
        with contextlib.redirect_stdout(stream):
            code = contracts.main([*args, "--json"], root=self.root, checkout=True)
        self.assertEqual(code, exit, stream.getvalue())
        body = json.loads(stream.getvalue())
        self.assertEqual(body["schemaVersion"], 1)
        self.assertEqual(body["command"], "contracts")
        for private in [str(self.root), "private-token", DOMAIN, "list_books", "listBooks", "Book.", "engine/"]:
            self.assertNotIn(private, stream.getvalue())
        return body

    def test_reader_progress_reports_both_operations_in_library_coverage(self):
        self.write(API, FUNCTION + """
pub fn reader_position(db: String, id: u32) -> Result<u32, String> {
    load(db, id)
}
pub fn set_position_checked(db: String, id: u32) -> Result<u32, String> {
    save(db, id)
}
""")
        matrix = self.result("coverage")["matrix"]
        counts = {row["feature"]: row["rust"] for row in matrix}
        self.assertEqual(counts, {"library": 3})

    def test_summary_exposes_evidence_without_source_values_or_write_commands(self):
        verify = self.checkout("verify")
        self.assertEqual(verify["freshness"], "missing")
        self.assertEqual(verify["findings"], {"generation": 1})
        self.assertEqual(verify["matrix"], [])
        self.write("engine/cli/tests/list.rs", 'rpc::terminal(&state, "list_books", params);')
        report = self.checkout("coverage")
        self.assertEqual(report["counts"]["cliTests"], 1)
        self.assertEqual(report["matrix"][0]["feature"], "library")
        self.assertEqual(report["matrix"][0]["flutter"], 1)
        self.assertEqual(report["status"], "ok")
        for options in [("stamp", "--write"), ("coverage", "--base", "HEAD"), ("verify", "--write")]:
            self.assertEqual(self.checkout(*options, exit=2)["status"], "invalid")
        self.assertFalse((self.root / STAMP).exists())
        self.write(DART, "")
        missing = self.checkout("coverage", exit=7)
        self.assertEqual(missing["reason"], "missingFlutter")

    def test_history_uses_the_selected_checkout_even_with_inherited_git_overrides(self):
        base = self.baseline()
        with patch.dict(os.environ, {"GIT_DIR": str(self.root / "private-token"),
                                     "GIT_WORK_TREE": str(self.root / "other-project")}):
            self.assertEqual(self.checkout("diff", "--base", base)["counts"]["changes"], 0)
        with patch.object(os, "get_exec_path", return_value=[".", str(Path.cwd()), str(self.root)]):
            with self.assertRaises(FileNotFoundError):
                contracts.sources._git_program(self.root)

    def test_summary_reports_breaking_changes_and_rejects_non_reference_input(self):
        base = self.baseline()
        self.write(DOMAIN, MODELS.replace("pub last_page: Option<u32>,", ""))
        result = self.checkout("diff", "--base", base, exit=1)
        self.assertEqual(result["status"], "failed")
        self.assertEqual(result["changeKinds"], {"breaking": 1})
        self.assertEqual(result["findings"]["compatibility"], 1)
        with patch.object(subprocess, "run", side_effect=AssertionError("attempted Git")):
            for ref in ["private-token;whoami", "release..HEAD", "origin//main", "refs/../HEAD", "HEAD:foo",
                        "HEAD@{1}", "refs/.local", "HEAD^0/path", "X" * 256, "0" * 40, "0" * 64]:
                self.assertEqual(self.checkout("diff", "--base", ref, exit=2)["status"], "invalid")

    def test_summary_retains_totals_when_detail_is_truncated(self):
        self.write(API, FUNCTION * 150)
        failure = self.checkout("verify", exit=1)
        self.assertGreater(failure["findings"]["omitted"], 0)
        self.assertEqual(sum(failure["findings"].values()),
                         failure["counts"]["errors"] + failure["counts"]["warnings"])

    def test_prepared_restore_requires_the_correct_mode_and_authorization(self):
        self.write(API, FUNCTION + """
pub fn restore_backup_preview(db: String, path: String) -> Result<u32, String> {
    PreparedRestore::path(file).and_then(|input| input.preview(&db))
}
pub fn restore_backup_checked(db: String, path: String, preview_id: String) -> Result<u32, String> {
    PreparedRestore::path(file).and_then(|input| input.confirm(&db, &preview_id)).and_then(|approved| approved.apply())
}
pub fn recover_legacy_preview(db: String, path: String) -> Result<u32, String> {
    PreparedRestore::path(file).and_then(|input| input.preview_missing(&db))
}
pub fn recover_legacy_checked(db: String, path: String, preview_id: String) -> Result<u32, String> {
    PreparedRestore::path(file).and_then(|input| input.confirm_missing(&db, &preview_id)).and_then(|approved| approved.apply())
}
""")
        routes = ROUTE.replace('_ => Err', """
        "restore_backup_preview" => upload::restore_path(state, string(params,"path")?, upload::RestoreMode::Preview),
        "restore_backup_checked" => upload::restore_path(state, string(params,"path")?, upload::RestoreMode::checked(params)?),
        "recover_legacy_preview" => upload::restore_path(state, string(params,"path")?, upload::RestoreMode::RecoveryPreview),
        "recover_legacy_checked" => upload::restore_path(state, string(params,"path")?, upload::RestoreMode::recovery_checked(params)?),
        "restore_backup_preview_upload" => upload::restore_upload(state, params, upload::RestoreMode::Preview),
        "restore_backup_checked_upload" => upload::restore_upload(state, params, upload::RestoreMode::checked(params)?),
        "recover_legacy_preview_upload" => upload::restore_upload(state, params, upload::RestoreMode::RecoveryPreview),
        "recover_legacy_checked_upload" => upload::restore_upload(state, params, upload::RestoreMode::recovery_checked(params)?),
        _ => Err""")
        helper = """
    fn preview_id(params: &Map) -> Result<&str, String> {
        let id = params.get("previewId")?;
        restore::validate_preview_id(id)?;
        Ok(id)
    }
    pub(super) fn checked(params: &Map) -> Result<Self, String> {
        Ok(Self::Checked(Self::preview_id(params)?))
    }
    pub(super) fn recovery_checked(params: &Map) -> Result<Self, String> {
        Ok(Self::RecoveryChecked(Self::preview_id(params)?))
    }
pub(super) fn restore_path(state: &State, path: &Path, mode: RestoreMode) -> Result<Value, String> {
    restore(state, file, old, mode)
}
pub(super) fn restore_upload(state: &State, params: &Map, mode: RestoreMode) -> Result<Value, String> {
    restore(state, payload(params, limit as u64)?, old, mode)
}
pub(super) fn restore(state: &State, file: File, old: bool, mode: RestoreMode) -> Result<Value, String> {
    let input = PreparedRestore::read(file, old);
    match mode {
        RestoreMode::Preview => { encode(archive.preview(&db)) }
        RestoreMode::Checked(id) => {
            let approved = input.and_then(|archive| archive.confirm(&db, id))?;
            encode(approved.apply())
        }
        RestoreMode::RecoveryPreview => { encode(archive.preview_missing(&db)) }
        RestoreMode::RecoveryChecked(id) => {
            let approved = input.and_then(|archive| archive.confirm_missing(&db, id))?;
            encode(approved.apply())
        }
    }
}
"""
        path = "engine/server/src/rpc/upload.rs"
        self.write(RPC, routes)
        self.write(path, helper)
        body = self.result()
        self.assertTrue(body["ok"], body)
        self.assertEqual(body["counts"]["http"], 5)
        for token in ("confirm(", "validate_preview_id(", "apply(", "preview(",
                      "confirm_missing(", "preview_missing(", "Self::RecoveryChecked("):
            self.write(path, helper.replace(token, "removed("))
            self.failure("contracts.missingDispatch")
        self.write(path, helper)
        self.write(RPC, routes.replace("RestoreMode::checked(params)?", "RestoreMode::Preview"))
        self.failure("contracts.missingDispatch")
        for operation, wrong in (("::recovery_checked(", "::checked("),
                                 ("::RecoveryPreview", "::Preview")):
            self.write(RPC, routes.replace(operation, wrong))
            self.failure("contracts.missingDispatch")
        # A correct path adapter cannot cover an unchecked browser upload.
        for operation, wrong in (("::recovery_checked(params)?", "::checked(params)?"),
                                 ("::RecoveryPreview", "::Preview"),
                                 ("::checked(params)?", "::Preview"),
                                 ("::Preview", "::checked(params)?")):
            target = "restore_upload(state, params, upload::RestoreMode" + operation
            self.write(RPC, routes.replace(target, target.replace(operation, wrong)))
            self.failure("contracts.missingDispatch")
        self.write(RPC, routes)
        self.write(path, helper.replace("old, mode)\n}\npub(super) fn restore(",
                                        "old, RestoreMode::Legacy(true))\n}\npub(super) fn restore("))
        self.failure("contracts.missingDispatch")

    def rust_routes(self, path=None, before=None, after=None):
        """Mutate actual dispatch owners in memory, without generated or production writes."""
        if not hasattr(self, "_dispatch_files"):
            root = Path(__file__).resolve().parents[1]
            modules = (root / RPC).with_suffix("").glob("*.rs")
            paths = [API, RPC, *(file.relative_to(root).as_posix() for file in modules)]
            self._dispatch_files = contracts.sources.read_files(root, paths)
            self._signatures = contracts.rust.functions(self._dispatch_files[API], contracts.Findings())
        files = self._dispatch_files.copy()
        if path:
            self.assertIn(before, files[path])
            files[path] = files[path].replace(before, after, 1)
        findings = contracts.Findings()
        server, _, implemented = contracts.clients.routes(files, findings, self._signatures)
        if not path:
            self.assertEqual((server & self._signatures.keys()) - implemented, set())
        return server, implemented, findings.issues

    def test_upload_methods_require_bounded_handles_and_exact_engine_operations(self):
        upload = "engine/server/src/rpc/upload.rs"
        server, implemented, issues = self.rust_routes()
        self.assertFalse(issues, issues)
        self.assertTrue({"storage_clear_books_upload", "import_upload", "recover_legacy_preview_upload"} <= server)
        self.assertTrue({"recover_legacy_options", "recover_portable_selected",
                         "recover_portable_illustrated_options", "restore_backup_checked"} <= implemented)
        for path, before, after, operation in (
            (RPC, "return document.json(state, params)", "return Ok(Value::Null)", "import_upload"),
            (upload, "stage(reader, limit, Some(length))", "stage(reader, limit, None)", "import_upload"),
            (upload, ".read(&mut chunk)", ".read(&mut other)", "import_upload"),
            (upload, "file.write_all(&chunk[..read])", "other.write_all(&chunk[..read])", "import_upload"),
            (upload, "bytes += read as u64", "bytes += 0", "import_upload"),
            (upload, "restore::job::upload(bytes, length)?", "()", "restore_backup_job"),
            (upload, 'params.get("operationId")', 'params.get("bogus")', "restore_backup_job"),
            (upload, 'id.as_str().ok_or(INVALID)?, run', '"forged", run', "restore_backup_job"),
            (API, 'PreparedRestore::path(path)?.confirm(&db, &id)?.apply()?', 'other()', "restore_backup_job"),
            (upload, '"previewId" => !permits_review', '"previewId" => false', "storage_clear_books_upload"),
            (upload, "Self::Import => import(state, params, open)", "Self::Import => Ok(Value::Null)", "import_upload"),
            (upload, "local::load_import_file(file, path)", "local::load_import(path)", "import_upload"),
            (upload, "local::save_import(", "local::overwrite(", "import_upload"),
            (upload, "open(backup::MAX_FILE as u64)", "open(u64::MAX)", "storage_clear_books_upload"),
            (upload, "preview.as_deref()", "None", "storage_clear_books_upload"),
            (upload, "Self::Restore(mode) => restore_upload(state, params, mode, open)",
             "Self::Restore(mode) => Ok(Value::Null)", "restore_backup_checked"),
            (upload, "PreparedRestore::read(file, old)", "PreparedRestore::read(other, old)", "restore_backup_checked"),
            (upload, "open(limit as u64)", "open(0)", "restore_backup_checked"),
            (upload, 'portable(params, "name", true)', 'portable(params, "name", false)', "recover_portable_selected"),
            (RPC, 'illustrated(params, "path", false)', 'portable(params, "path", false)',
             "recover_portable_illustrated_options"),
            (upload, "Self::RecoveryOptions)", "Self::RecoveryPreview)", "recover_legacy_options"),
            (upload, "Self::preview_id(params)?;", '"forged";', "recover_legacy_selected"),
            (upload, "approved.apply().map_err(restore::checked_error)", "Ok(())", "recover_legacy_selected"),
            (upload, "confirm_missing_selected(&db, id, slots)", "confirm_missing(&db, id)", "recover_legacy_selected"),
            (API, "input.confirm_portable_missing_selected(", "input.confirm_missing_selected(", "recover_portable_selected"),
        ):
            with self.subTest(before=before):
                server, implemented, _ = self.rust_routes(path, before, after)
                self.assertNotIn(operation, server if operation.endswith("_upload") else implemented)

    def test_restore_job_browser_streams_only_the_selected_blob_and_review(self):
        root = Path(__file__).resolve().parents[1]
        files = contracts.sources.read_files(root, [API, DART])
        signature = contracts.rust.functions(files[API], contracts.Findings())["restore_backup_job"]

        def check(body):
            findings = contracts.Findings()
            adapter = contracts.bindings.adapters(body, findings)["restoreBackupJob"]
            contracts.bindings.compare("restore_backup_job", signature, adapter, findings)
            return findings.issues

        body = files[DART].split("Future<RestorePreview> restoreBackupJob(", 1)[1]
        body = "Future<RestorePreview> restoreBackupJob(" + body.split("\nFuture<", 1)[0]
        self.assertFalse(check(body))
        for old, replacement in (
            ("restore_backup_checked_upload", "restore_backup_preview_upload"),
            ("'name': 'snapshot.backup'", "'name': path"),
            ("'operationId': operationId", "'operationId': previewId"),
            ("'previewId': ?previewId", "'previewId': 'other'"),
            ("baseUrl, path, header", "baseUrl, db, header"),
        ):
            with self.subTest(old=old):
                self.assertIn(old, body)
                self.assertTrue(check(body.replace(old, replacement)))

    def test_http_overloads_and_profile_adapters_require_their_own_branch(self):
        implemented = self.rust_routes()[1]
        for before, after, operation in (
            ('match opt_string(params, "operationId")?', 'match opt_string(params, "unrelated")?', "browse_opds_request"),
            ("api::import_opds_request(db(), url, format, title, id)", "api::import_opds(db(), url, format, title)",
             "import_opds_request"),
            ('if params.contains_key("episode")', 'if params.contains_key("other")', "offline_media_start_episode"),
            ("api::plugin_catalog_for_profile(", "api::unrelated(", "plugin_catalog"),
            ("api::plugin_catalog_for_profile(", "api::plugin_catalog(", "plugin_catalog"),
            ("encode(api::wasm_fetch_repository_index_for_preview(\n                dir(),",
             "encode(api::wasm_fetch_repository_index_for_preview(\n                other(),",
             "wasm_fetch_repository_index"),
            ("api::wasm_fetch_repository_index_for_preview(dir(),", "api::wasm_fetch_repository_index_for_preview(other(),",
             "wasm_fetch_repository_index_for_preview"),
        ):
            with self.subTest(operation=operation):
                self.assertIn(operation, implemented)
                self.assertNotIn(operation, self.rust_routes(RPC, before, after)[1])

    def test_denial_arms_and_keyless_subtitles_are_not_blanket_exemptions(self):
        for before, after in (
            ('"local_issue_counts" if state.lan_tls.is_some()', '"local_issue_counts" if other()'),
            ('Err("source.permission".into())\n        }\n        "wasm_source_access"',
             'Ok(Value::Null)\n        }\n        "wasm_source_access"'),
            ('"close_video" =>', '"close_video" => other(), "close_video" =>'),
        ):
            with self.subTest(before=before):
                issues = self.rust_routes(RPC, before, after)[2]
                self.assertIn("contracts.duplicateRoute", {item["code"] for item in issues})
        path = "engine/server/src/rpc/translation.rs"
        for before, after in (('get("apiKey")', 'get("unrelated")'), ("String::new()", "secret()")):
            _, implemented, issues = self.rust_routes(path, before, after)
            self.assertTrue("translation_subtitle_approve" not in implemented or
                            any(issue["code"] == "contracts.dispatchKeys" for issue in issues))
        for path, before, after, operation in (
            (RPC, "translation::dispatch(state, method, params)", 'translation::dispatch(state, "other", params)',
             "translation_subtitle_approve"),
            (RPC, "run(state, params)?", "other(state, params)?", "cover"),
            ("engine/server/src/rpc/binary.rs", "Some(run)", "Some(other)", "cover"),
            ("engine/server/src/rpc/downloads.rs", "snapshot(update(db, id, chapters)?)",
             "snapshot(unrelated(db, id, chapters)?)", "downloads_add"),
            ("engine/server/src/rpc/sources.rs", "query(dir, method, params, checked)",
             'query(dir, "other", params, checked)', "wasm_source_catalog"),
        ):
            with self.subTest(operation=operation):
                self.assertNotIn(operation, self.rust_routes(path, before, after)[1])

    def test_request_approval_is_deserialize_only_and_must_not_escape_inside_a_response(self):
        model = """
#[derive(Deserialize)]
pub struct WasmRequestApproval {
    pub bearer: String,
}
"""
        self.write(DOMAIN, MODELS + model)
        self.write(API, FUNCTION + "pub fn approve(input: WasmRequestApproval) -> bool { accept(input) }\n")
        self.assertTrue(self.result()["ok"])
        self.write(DOMAIN, MODELS + model.replace("derive(Deserialize)", "derive(Serialize, Deserialize)"))
        self.failure("contracts.serde")
        self.write(DOMAIN, MODELS.replace("pub id: u32,", "pub id: u32, pub nested: Vec<WasmRequestApproval>,") + model)
        self.failure("contracts.serde")

    def test_native_client_requires_conditional_selection_and_no_public_route(self):
        self.write(API, FUNCTION + "pub fn video_cast() -> bool { cast() }\n"
                   "pub fn import_named_file() -> bool { pick() }\n")
        self.write("app/lib/bridge/picker.dart", "import 'api_client_io.dart'\n"
                   "    if (dart.library.js_interop) 'picked_file_web.dart' as device\n"
                   "    show importNamedFile;\nrun() => device.importNamedFile();")
        self.write("app/lib/device.dart", "import 'stub.dart' if (dart.library.io) 'cast_native.dart';")
        self.write("app/lib/cast_native.dart", "import 'api_client.dart' as api;\nrun() => api.videoCast();")
        result = self.result()
        self.assertTrue(result["ok"], result)
        self.assertEqual(result["counts"]["flutter"], 3)
        self.assertEqual(result["counts"]["nativeOnly"], 2)
        self.assertEqual(result["counts"]["http"], 1)
        self.write("app/lib/shared.dart", "import 'cast_native.dart';")
        self.failure("contracts.missingAdapter")
        self.write(RPC, ROUTE.replace('_ => Err', '"video_cast" => api::video_cast(), _ => Err'))
        self.failure("contracts.privateRoute")

    def test_terminal_uploads_must_have_a_matching_allowlist_entry(self):
        source = "engine/cli/src/transfer.rs"
        self.write(source, 'fn recover() { input.upload(ctx, "terminal_recover_legacy_checked", params) }')
        self.failure("contracts.terminalRoute")
        base = (self.root / TERMINAL).read_text()
        self.write(TERMINAL, base.replace('_ => Err', '"terminal_recover_legacy_checked" => run(), _ => Err'))
        self.assertTrue(self.result()["ok"])

    def test_matrix_requires_real_call_sites_and_keeps_native_only_methods_private(self):
        self.write(API, FUNCTION + "\npub fn device_vault_slot(db: String) -> String { slot(db) }\n")
        body = self.result("coverage")
        self.assertTrue(body["ok"], body)
        row = next(item for item in body["matrix"] if item["feature"] == "library")
        for key in ("rust", "http", "flutter", "cli", "tests"):
            self.assertEqual(row[key], 1, key)
        self.assertEqual(body["counts"]["models"], 2)
        self.assertEqual(body["counts"]["nativeOnly"], 1)
        self.write("engine/cli/src/catalog.rs", '// ctx.rpc("list_books", json!({}))\n')
        self.assertEqual(self.result()["counts"]["cli"], 0)
        self.write(RPC, ROUTE.replace('_ => Err', '"device_vault_slot" => api::device_vault_slot(db()),\n        _ => Err'))
        self.failure("contracts.privateRoute")

    def test_disconnected_dispatch_mismatched_labels_response_and_request_keys_are_errors(self):
        for changed, expected in [
            (ADAPTER.replace("'bookId'", "'other'"), "contracts.requestKeys"),
            (ADAPTER.replace("int? bookId", "int bookId"), "contracts.parameters"),
            (ADAPTER.replace("List<Book>", "Book?"), "contracts.response"),
            (ADAPTER.replace("'list_books'", "'missing'"), "contracts.method"),
        ]:
            with self.subTest(expected):
                self.write(DART, changed)
                self.failure(expected)
        self.write(DART, ADAPTER)
        self.write(RPC, ROUTE.replace('"list_books"', '"unregistered"'))
        self.failure("contracts.missingRoute")
        self.write(RPC, ROUTE + ROUTE)
        self.failure("contracts.duplicateRoute")

    def test_device_only_stub_cannot_count_as_an_http_implementation(self):
        stub = ADAPTER.split("async =>")[0] + "=> Future.error(UnsupportedError('import.deviceOnly'));"
        self.write(DART, stub)
        self.failure("contracts.missingAdapter")
        self.write(DART, ADAPTER)
        base = self.baseline()
        self.write(DART, stub)
        self.failure("contracts.breaking", operation="diff", base=base)

    def test_nullable_web_fallback_requires_the_same_rpc_and_an_exact_success_decoder(self):
        guarded = """
Future<List<Book>?> listBooks({required String db, int? bookId}) async {
  try {
    return _many(await httpApiClient.call('list_books', {'bookId': bookId}), Book.fromJson);
  } on RpcFailure catch (error) {
    if (error.message != "unknown RPC method 'list_books'") rethrow;
    return null;
  }
}
"""
        self.write(DART, guarded)
        self.assertTrue(self.result()["ok"])
        for bad in (
            guarded.replace("unknown RPC method 'list_books'", "unknown RPC method 'other'"),
            guarded.replace("rethrow;", "return null;"),
            guarded.replace("Book.fromJson", "Other.fromJson"),
            guarded.replace("_many(", "_one("),
            guarded.replace("try {", "try { if (bookId == null) return null;"),
            guarded.replace("List<Book>?", "List<String>?"),
        ):
            self.write(DART, bad)
            self.failure("contracts.response")

    def test_legacy_recovery_options_require_a_positive_wire_discriminator(self):
        bindings = contracts.bindings
        method = """
Future<Book> recoverLegacyOptions({required String db, required String path}) async =>
  _one(await httpApiClient.call('recover_legacy_preview', {
    'path': path, 'withChoices': true,
  }), Book.fromJson);
"""
        for wire, valid in (
            (method, True),
            (method.replace("true", "false"), False),
            (method.replace("recover_legacy_preview", "restore_backup_preview"), False),
            (method.replace("'path': path,", ""), False),
            (method.replace("'path': path,", "'path': path, 'extra': true,"), False),
        ):
            findings = contracts.Findings()
            adapter = bindings.adapters(wire, findings)["recoverLegacyOptions"]
            rust = contracts.rust.Signature(1, (("db", "String"), ("path", "String")), "Book")
            bindings.compare("recover_legacy_options", rust, adapter, findings)
            self.assertEqual(not findings.issues, valid, findings.issues)

    def test_terminal_requires_explicit_approval_even_for_existing_web_methods(self):
        self.write(TERMINAL, 'fn terminal() { if method == "list_books" { return dispatch(state, method, params); } }')
        self.assertTrue(self.result()["ok"])
        self.write(TERMINAL, 'fn terminal() { match method { _ => Err("denied") } }')
        self.failure("contracts.terminalRoute")
        self.write(TERMINAL, 'fn terminal() { match method { _ => dispatch(state,method,params) } }')
        self.failure("contracts.terminalWildcard")

    def test_registration_must_lead_to_matching_operation_and_argument_names(self):
        wrong = ROUTE.replace('api::list_books', 'api::different')
        self.write(RPC, wrong + "\nfn unused() { api::list_books(db(), None) }\n")
        self.failure("contracts.missingDispatch")
        self.write(RPC, ROUTE.replace('"bookId"', '"other"'))
        self.failure("contracts.dispatchKeys")
        self.write(RPC, ROUTE)
        self.write(DART, ADAPTER.replace("listBooks", "anotherCall"))
        self.failure("contracts.missingAdapter")

    def test_models_must_be_named_in_the_static_generator_inputs(self):
        self.write(GENERATOR, 'SOURCES = [GENERATED / "other.dart"]\n')
        self.failure("contracts.modelSource")
        self.write(GENERATOR, 'SOURCES = []\nraise AssertionError("never execute a checkout")\n')
        self.failure("contracts.modelSource")
        self.write(GENERATOR, 'SOURCES = [GENERATED / "domain.dart"]\n')
        self.write(DOMAIN, MODELS.replace('    OnHold,', '    OnHold(String),'))
        self.failure("contracts.enumShape")
        self.write(DOMAIN, MODELS.replace("pub last_page", '#[serde(rename = "old")]\n    pub last_page'))
        self.failure("contracts.wireName")

    def test_stamp_is_stable_across_formatting_and_never_opens_output_files(self):
        real_open = Path.open
        def guarded(path, *args, **kwargs):
            if ("generated" in path.parts or path.name.startswith("frb_generated")
                    or path.name == "wire_models.dart"):
                self.fail("binding content opened")
            return real_open(path, *args, **kwargs)

        with patch.object(Path, "open", guarded):
            self.failure("contracts.missingStamp", require_stamp=True)
            stamp = contracts.metadata(self.root)
            self.assertFalse((self.root / STAMP).exists())
            self.write(STAMP, json.dumps(stamp))
            self.assertEqual(self.result()["freshness"]["status"], "current")
            self.write(API, FUNCTION.replace("load(db, book_id)", "fetch(db, book_id)"))
            self.assertEqual(contracts.metadata(self.root), stamp)
            self.write(DOMAIN, MODELS.replace("u32,", "u32 ,").replace("Reading,", "Reading,\n    Future,"))
            self.failure("contracts.staleStamp")
            self.write(DOMAIN, MODELS)
            self.write(GENERATOR, 'SOURCES = [GENERATED / "domain.dart"]\n# New decoder\n')
            self.failure("contracts.staleStamp")

    def test_history_allows_optional_growth_flags_unknown_enum_and_rejects_breaking_changes(self):
        base = self.baseline()
        self.write(DOMAIN, MODELS.replace("pub id:", "pub note: Option<String>,\n    pub id:")
                   .replace("Reading,", "Reading,\n    Future,"))
        body = self.result("diff", base=base)
        self.assertTrue(body["ok"], body)
        changes = {row["kind"] for row in body["changes"]}
        self.assertTrue({"optionalFieldAdded", "variantAdded"} <= changes)
        self.assertIn("contracts.unknownVariant", {i["code"] for i in body["issues"]})
        for changed in (
            MODELS.replace("Option<u32>", "u32"),
            MODELS.replace("pub id: u32,", "pub id: u32, pub extra: String,"),
            MODELS.replace("pub id: u32,", "pub id: String,"),
            MODELS.replace("OnHold,", ""),
        ):
            with self.subTest(changed):
                self.write(DOMAIN, changed)
                self.failure("contracts.breaking", base=base)
        self.write(DOMAIN, MODELS)
        self.write(API, "pub fn other() -> String { value() }")
        self.failure("contracts.breaking", operation="diff", base=base)

    def test_omitted_non_null_fields_require_both_decoders_and_cannot_lose_fallbacks(self):
        base = self.baseline()
        generator = (self.root / GENERATOR).read_text(encoding="utf-8")
        fallback = generator + 'RESPONSE_DEFAULTS = {"Book": {"isPinned": "false"}}\n'
        added = MODELS.replace("pub id:", "pub is_pinned: bool,\n    pub id:")
        defaulted = added.replace("pub is_pinned:", "#[serde(default)]\n    pub is_pinned:")
        for model, script in ((added, fallback), (defaulted, generator),
                              (defaulted, fallback.replace("isPinned", "other")),
                              (defaulted, fallback.replace("false", "null"))):
            with self.subTest(model=model, script=script):
                self.write(DOMAIN, model)
                self.write(GENERATOR, script)
                self.failure("contracts.breaking", operation="diff", base=base)
        self.write(DOMAIN, defaulted)
        self.write(GENERATOR, fallback)
        body = self.result("diff", base=base)
        self.assertTrue(body["ok"], body)
        self.assertIn("defaultedFieldAdded", {row["kind"] for row in body["changes"]})
        updated = self.baseline()
        self.write(GENERATOR, generator)
        self.failure("contracts.breaking", operation="diff", base=updated)
        self.write(GENERATOR, fallback)
        self.write(DOMAIN, added)
        self.failure("contracts.breaking", operation="diff", base=updated)

    def test_stamp_write_is_explicit_idempotent_and_preserves_unrelated_data(self):
        def run(*args):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                result = contracts.main([*args, "--json"], root=self.root)
            body = json.loads(output.getvalue())
            self.assertEqual(body["ok"], result == 0)
            return result
        self.assertEqual(run("verify", "--write"), 2)
        path = self.root / STAMP
        self.assertFalse(path.exists())
        self.assertEqual(run("stamp", "--write"), 0)
        self.assertEqual(run("verify", "--require-stamp"), 0)
        prior = path.stat().st_mtime_ns
        self.assertEqual(run("stamp", "--write"), 0)
        self.assertEqual(path.stat().st_mtime_ns, prior)
        self.write(STAMP, '{"unrelated":true}')
        self.assertEqual(run("stamp", "--write"), 2)
        self.assertEqual(json.loads(path.read_text(encoding="utf-8")), {"unrelated": True})

    def test_access_helpers_reject_links_generated_output_and_path_escape(self):
        blocked = ["../outside.rs", "app/lib/bridge/generated/api.dart",
                   "app/lib/bridge/http/wire_models.dart", "engine/src/frb_generated.rs"]
        with patch.object(Path, "open", side_effect=AssertionError("opened a forbidden path")):
            self.assertEqual(contracts.sources.read_files(self.root, blocked), {})
        alias = self.root / "engine/src/domain/alias.rs"
        try:
            alias.symlink_to(self.root / API)
        except OSError:
            return
        self.assertEqual(self.result()["status"], "invalid")

    def test_cli_json_invalid_base_and_missing_subproject_are_safe(self):
        private = "--bad-path-private"
        buffer = io.StringIO()
        with contextlib.redirect_stdout(buffer):
            result = contracts.main(["diff", "--base", private.replace("--", ""), "--json"], root=self.root)
        self.assertEqual(result, 2)
        self.assertFalse(json.loads(buffer.getvalue())["ok"])
        self.assertNotIn("bad-path-private", buffer.getvalue())
        body = contracts.report(self.root / "other")
        self.assertEqual(body["status"], "notApplicable")
        self.assertEqual(body["issues"], [])

    def test_duplicate_declarations_missing_public_errors_and_version_skew(self):
        self.write(API, FUNCTION + FUNCTION)
        self.failure("contracts.duplicateApi")
        self.write(API, FUNCTION)
        self.write("engine/cli/src/messages.rs", 'match code { "busy" => (), _ => () }')
        self.write("engine/cli/src/catalog.rs", 'CliError::new("source_unavailable")')
        self.failure("contracts.errorMapping")
        self.write("engine/cli/src/catalog.rs", 'CliError::new("busy")')
        self.write("app/pubspec.yaml", "  flutter_rust_bridge: 2.14.0\n")
        self.failure("contracts.versionSkew")


if __name__ == "__main__":
    unittest.main()
