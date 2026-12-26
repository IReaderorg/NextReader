"""Static call-site evidence. Registration by itself never implies client use."""
from collections import Counter
import re

from . import API, DART, MESSAGES, RPC, TERMINAL
from . import bindings
from .rust import camel, clean, compact

_GROUP = re.compile(r'"([a-z]\w*)"\s*(?=\||=>)')
_LABEL = re.compile(r'"([a-z]\w*)"')
_ARM = re.compile(r'((?:"[a-z]\w*"\s*\|\s*)*"[a-z]\w*"|\b_)\s*(if\s+[^;{}]*?)?=>')
_KEY = re.compile(r'"([a-zA-Z]\w*)"')
_CLOSURE = re.compile(r'let\s+(\w+)\s*=\s*\|\|[^;]*?params,\s*"([A-Za-z]\w*)"')
_CALL = re.compile(r"\bapi::(\w+)\b")
_RPC = re.compile(r'\b(?:ctx|self)\s*\.\s*(?:rpc|cleanup)\s*\(\s*"([a-z]\w*)"')
_UPLOAD = re.compile(r'\.\s*upload\s*\(\s*ctx\s*,\s*"([a-z]\w*)"')
_TRANSPORT = re.compile(r'\btransport::request\([^;]{0,160}?"([a-z]\w*)"')
_SWITCH = re.compile(r'\blet\s+(?:\([^;=]*\bmethod\b[^;=]*\)|method)\s*=\s*([^;]+);')
_IMPORT = re.compile(r"""import\s+['"][^'"]*\b(api_client(?:_io)?|generated/api|protected_providers)\.dart['"](?:\s+as\s+(\w+))?""")
_ERROR = re.compile(r'\bCliError::new\(\s*"([a-z]\w*)"')
_TESTS = ("engine/tests/", "engine/server/tests/", "app/test/", "app/integration_test/", "engine/cli/tests/")
_CLI = "engine/cli/src/"


def _private(name):
    return name.startswith(("kv_", "device_vault_")) or name in {
        "peer_addresses", "peer_discover", "peer_start", "peer_status", "peer_receive", "peer_finish",
        "speech_discover_authenticated",
        "personal_sync_web_dav_url", "personal_sync_web_dav",
        "webdav_source", "webdav_target", "webdav_upload", "webdav_preview", "webdav_finish",
        "import_cloud_credential", "tracking_import", "art_generate_authenticated", "art_available_models",
        "speech_authenticated", "speech_probe_authenticated",
    }


def _arms(text):
    """Keep delegated methods, shared branches and precondition guards together."""
    arms = {}
    matches = list(_ARM.finditer(text))
    for i, match in enumerate(matches):
        body = text[match.end():matches[i+1].start() if i+1 < len(matches) else len(text)]
        for name in _LABEL.findall(match[1]):
            arms[name] = arms.get(name, "") + (match[2] or "") + body
    for branch in re.finditer(r'if\s+method\s*==\s*"([a-z]\w*)"\s*\{([^{}]*)}', text):
        arms.setdefault(branch[1], branch[2])
    return arms


def _function(text, name):
    """Bound a named Rust function to its aligned closing brace."""
    start = re.search(r"(?m)^( *)(?:pub(?:\(\w+\))?\s+)?fn\s+" + name + r"\s*\(", text)
    if start:
        end = re.search(r"(?m)^" + start[1] + r"}\s*$", text[start.end():])
        if end:
            return text[start.start():start.end()+end.end()]
    return ""


def _prepared_restore(files, name, body, handlers):
    """Path and upload RPCs share a bounded file handle adapter. Follow
    the selected mode to the same PreparedRestore operation as the native API."""
    if name not in {"restore_backup_preview", "restore_backup_checked",
                    "recover_legacy_preview", "recover_legacy_checked"}:
        return None
    route = compact(body)
    browser = compact(handlers.get(name + "_upload", ""))
    upload = clean(files.get("engine/server/src/rpc/upload.rs", "")).partition("#[cfg(test)]")[0]
    entry = compact(_function(upload, "restore_path"))
    uploaded = compact(_function(upload, "restore_upload"))
    restore = compact(_function(upload, "restore"))
    native = compact(_function(clean(files.get(API, "")), name))
    if ("upload::restore_path(" not in route or "upload::restore_upload(state,params," not in browser
            or any("restore(state," not in adapter or ",mode)" not in adapter for adapter in (entry, uploaded))
            or "PreparedRestore::read(" not in restore
            or "matchmode{" not in restore or "PreparedRestore::path(" not in native):
        return None
    preview = name.endswith("_preview")
    recovery = name.startswith("recover_legacy_")
    prefix = "Recovery" if recovery else ""
    mode = prefix + ("Preview" if preview else "Checked(id)")
    branch = restore.partition("RestoreMode::" + mode + "=>")[2].split("RestoreMode::", 1)[0]
    if preview:
        operation = ".preview_missing(" if recovery else ".preview("
        if (all("upload::RestoreMode::" + mode in arm for arm in (route, browser))
                and operation in branch and operation in native):
            return body
        return None
    factory = "recovery_checked" if recovery else "checked"
    checked = _function(upload, factory)
    review_id = _function(upload, "preview_id")
    operation = ".confirm_missing" if recovery else ".confirm"
    shared = ("validate_preview_id(id)?" in compact(review_id)
              and "Self::" + prefix + "Checked(Self::preview_id(params)?)" in compact(checked))
    # Older revisions validated the restore ID directly inside checked().
    inline = (not recovery and "validate_preview_id(id)?" in compact(checked)
              and "Self::Checked(id)" in compact(checked))
    if (all("upload::RestoreMode::" + factory + "(params)?" in arm for arm in (route, browser))
            and (shared or inline)
            and operation + "(&db,id)" in branch and operation + "(&db,&preview_id)" in native
            and ".apply()" in branch and ".apply()" in native):
        return body + checked + (review_id if shared else '')
    return None


def routes(files, findings, api=None):
    """Only top-level RPC registration grants a browser route. Check that the
    selected dispatcher still has an implementation of the operation."""
    source = clean(files.get(RPC, ""))
    counts = Counter()
    handlers = {}
    for block in re.split(r"(?m)^(?:pub\s+)?fn dispatch\(", source)[1:]:
        block = re.split(r"(?m)^}", block, maxsplit=1)[0]
        # Binary results and legacy JSON use the same registered functions.
        # Count their routes only when dispatch invokes the chosen handler.
        delegated = re.search(
            r"if\s+let\s+Some\((\w+)\)\s*=\s*binary::handler\(method\)\s*\{"
            r"\s*return\s+Ok\(\1\(state,\s*params\)\?",
            block,
        )
        if delegated and re.search(r"\bmod\s+binary\s*;", source):
            binary = clean(files.get("engine/server/src/rpc/binary.rs", ""))
            registry = _function(binary, "handler")
            if re.search(r"\bmatch\s+method\s*\{", registry):
                counts.update(_GROUP.findall(registry))
                handlers.update(_arms(registry))
        # An early return may handle a restricted inspection mode first.
        declarations = re.split(r"\bmatch\s+method\s*{", block)
        if len(declarations) > 1:
            counts.update(_GROUP.findall(declarations[-1]))
            handlers.update(_arms(declarations[-1]))
    for name in sorted(counts):
        if counts[name] > 1:
            findings.issue("duplicateRoute", RPC, f"Keep a single registration for {name}.")
    server = set(counts)
    terminal_source = clean(files.get(TERMINAL, ""))
    terminal = {name for name, body in _arms(terminal_source).items()
                if not re.match(r"\s*(?:return\s+)?Err\s*\(", body)}
    for block in re.findall(r"matches!\(\s*method\s*,([^)]*)\)", terminal_source):
        terminal.update(_LABEL.findall(block))
    if re.search(r"\b_\s*=>\s*(?:{\s*)?(?:super::)?dispatch\s*\(", terminal_source) and not re.search(
            r"!\s*matches!\(\s*method\s*,", terminal_source):
        findings.issue("terminalWildcard", TERMINAL, "Require an explicit terminal method allowlist.")
    implemented = set()
    modules = {}
    private = set(server | terminal)
    for name, body in handlers.items():
        closures = ()
        if delegated := re.search(r"\b(\w+)::dispatch\s*\(", body):
            path = f"engine/server/src/rpc/{delegated[1]}.rs"
            if path not in modules:
                text = clean(files.get(path, ""))
                modules[path] = (_arms(text), _CLOSURE.findall(text))
            branches, closures = modules[path]
            body = branches.get(name, "")
        linked = _CALL.findall(body)
        private.update(linked)
        if name not in linked:
            body = _prepared_restore(files, name, body, handlers)
            if body is None:
                continue
        implemented.add(name)
        if api and name in api:
            expected = {camel(key) for key, _ in api[name].args} - bindings.CLIENT_PRIVATE
            expected -= bindings.LOCAL_ARGUMENTS.get(name, set())
            keys = set(_KEY.findall(body)) | {k for helper, k in closures if helper+"()" in body}
            if expected - keys:
                findings.issue("dispatchKeys", RPC, f"Check how {name} reads its named application arguments.")
    for name in sorted(private):
        if _private(name):
            findings.issue("privateRoute", RPC, f"Keep {name} behind the platform credential or preference owner.")
    return server, terminal, implemented


def _modules(files):
    """Count only registered production modules, excluding dev and bench cases."""
    if _CLI+"main.rs" not in files:
        return {p for p in files if p.startswith(_CLI)}
    pending = [_CLI+"main.rs"]
    modules = set()
    while pending:
        path = pending.pop()
        if path in modules or path not in files:
            continue
        modules.add(path)
        root = path.rpartition("/")[0] if path.endswith(("/main.rs", "/mod.rs")) else path[:-3]
        for name in re.findall(r"(?m)^(?:pub(?:\(crate\))?\s+)?mod\s+(\w+)\s*;", clean(files[path])):
            if name in {"tests", "dev", "benchmark", "fixture"}:
                continue
            pending.extend([f"{root}/{name}.rs", f"{root}/{name}/mod.rs"])
    return modules


def _cli(files, api, terminal, findings):
    calls, direct, codes = set(), set(), set()
    for path in sorted(_modules(files)):
        text = clean(files[path]).partition("#[cfg(test)]")[0]
        direct.update(_CALL.findall(text))
        calls.update(_RPC.findall(text))
        calls.update(_UPLOAD.findall(text))
        calls.update(_TRANSPORT.findall(text))
        if re.search(r"\.rpc\(\s*method\b", text):
            for block in _SWITCH.findall(text):
                calls.update(set(_LABEL.findall(block)) & set(api))
        codes.update(_ERROR.findall(text))
        if path == _CLI+"error.rs":
            codes.update(re.findall(r'=>\s*"([a-z]\w*)"', text))
    for name in sorted(calls - terminal):
        findings.issue("terminalRoute", TERMINAL, f"Review terminal authorization for {name} or remove the CLI call.")
    if MESSAGES in files:
        mapped = set(_GROUP.findall(clean(files[MESSAGES])))
        for code in sorted(codes - mapped - {"engine"}):
            findings.issue("errorMapping", MESSAGES, f"Provide a localized failure and recovery hint for {code}.")
    return (direct | (calls & terminal)) & set(api)


def _flutter(files, names, adapters, findings):
    calls, shared = set(), set()
    for path, text in files.items():
        if not path.startswith("app/lib/") or path == DART or "api" not in text:
            continue
        text = clean(text)
        parts = re.findall(r"""(?m)^part\s+['"]([a-zA-Z0-9_]+\.dart)['"];""", text)
        for name in parts:
            piece = files.get(path.rpartition("/")[0]+"/"+name)
            if piece:
                text += "\n"+clean(piece)
        for module, alias in _IMPORT.findall(text):
            prefix = rf"\b{alias}\s*\.\s*" if alias else r"(?<![\w.])"
            hits = set(re.findall(prefix + r"(\w+)\s*\(", text)) & names.keys()
            calls.update(hits)
            if module == "api_client":
                shared.update(hits)
    for name in sorted(shared - adapters.keys()):
        findings.issue("missingAdapter", DART, f"Provide a web implementation for the shared {name} call.")
    return {names[n] for n in calls}


def _tests(files, names):
    api = set(names.values())
    result = {key: set() for key in ("nativeTests", "httpTests", "flutterTests", "cliTests")}
    for path, text in files.items():
        if not path.startswith(_TESTS):
            continue
        text = clean(text)
        if path.startswith("app/"):
            values = set()
            if "http_api.dart" in text:
                values.update(set(re.findall(r"""['"]([a-z]\w*)['"]""", text)) & api)
            values.update(names[n] for n in re.findall(r"\bapi\.(\w+)\(", text) if n in names)
            result["flutterTests"].update(values)
        elif path.startswith(("engine/server/", "engine/cli/")):
            side = "httpTests" if path.startswith("engine/server/") else "cliTests"
            methods = re.findall(r'(?:\b(?:rpc(?:::terminal(?:_with_cancel)?|_ok|_err)?|request)\(\s*(?:[^,;\n]*,\s*)?|'
                                 r'"method"\s*:\s*)"([a-z]\w*)"', text)
            result[side].update(set(methods) & api)
        else:
            values = set(_CALL.findall(text))
            if re.search(r"\bapi::(?:\*|{)", text):
                values.update(re.findall(r"(?<![\w.:])([a-z]\w*)\s*\(", text))
            result["nativeTests"].update(values & api)
    return result


_GROUPS = {
    "diagnostics": ("library_diagnostics", "source_diagnostics"),
    "security": ("device_vault_", "create_lock_", "verify_lock_", "import_cloud_credential"),
    "preferences": ("kv_",),
    "backup": ("backup_", "restore_backup", "restore_preview", "recover_legacy_"),
    "downloads": ("storage_", "downloads_", "store_download", "evict_download", "store_linked_download", "evict_linked"),
    "sources": ("wasm_", "source_"),
    "plugins": ("plugin_",),
    "translation": ("translation_",),
    "rules": ("reading_pref", "reading_rule", "reading_server", "reading_reset", "prepare_text", "read_prepared"),
    "speech": ("speech_", "validate_wave"),
    "tracking": ("tracking_",),
    "sync": ("cloud_", "sync_config_", "drive_"),
    "community": ("community_",),
    "statistics": ("reading_statistics", "clear_reading", "record_reading", "set_reading_goals"),
    "migration": ("linked_", "link_source", "migration_", "preview_migration", "apply_migration", "undo_migration",
                  "refresh_", "save_linked_"),
    "notebook": ("quote_", "review_", "chapter_review", "annotation_", "create_annotation", "list_annotation",
                 "change_reader_bookmark", "edit_annotation", "delete_annotation", "chapter_highlights"),
    "library": ("list_books", "library_", "import_", "export_", "release_idle_", "save_book", "remove_book",
                "shelf_", "mark_", "restore_shelf_", "change_shelf_", "unfile_", "categories", "category_",
                "create_category", "delete_category", "set_", "apply_category", "preview_category",
                "read_chapter", "cover", "contents", "chapter_", "reader_font_", "search_", "bookmark",
                "batch_", "evict_", "clear_history", "remove_history_entry", "remove_history_selected",
                "clear_updates", "change_reviewed_updates", "dismiss_reviewed_updates", "preview_activity_clear",
                "clear_activity_reviewed", "reader_position"),
}


def coverage(files, api, models, findings):
    server, terminal, implemented = routes(files, findings, api)
    adapters = bindings.adapters(files.get(DART, ""), findings)
    names = {camel(name): name for name in api}
    for name in sorted(adapters.keys() - names.keys()):
        adapter, operations, _ = adapters[name]
        if operations & api.keys():
            findings.issue("adapterName", DART, f"Keep the shared Rust operation name in {name}.", adapter.line)
    web = set()
    for name, signature in api.items():
        adapter = adapters.get(camel(name))
        if adapter:
            web.add(name)
            bindings.compare(name, signature, adapter, findings)
            if name not in server:
                findings.issue("missingRoute", RPC, f"Review the HTTP adapter and explicit dispatch for {name}.")
        if name in server and name not in implemented:
            findings.issue("missingDispatch", RPC, f"Connect the registered {name} operation to the engine.")
    for name in sorted({m for _, methods, _ in adapters.values() for m in methods} - server):
        findings.issue("missingRoute", DART, f"Check the server registration for {name}.")
    bindings.generator(files, (api[n] for n in web), models, findings)
    for name, model in models.items():
        if len(model.flags) != 2:
            findings.issue("serde", model.path, f"Check both serialization directions for {name}.", model.line)

    methods = set(api)
    evidence = {
        "rust": methods,
        "nativeOnly": {m for m in methods if _private(m)},
        "http": server & implemented & methods,
        "webAdapters": web,
        "flutter": _flutter(files, names, adapters, findings),
        "cli": _cli(files, api, terminal, findings),
    }
    tests = _tests(files, names)
    evidence.update(tests)
    evidence["tests"] = set().union(*tests.values())
    findings.counts.update({key: len(rows) for key, rows in evidence.items()})
    findings.counts.update(models=len(models), routes=len(server), terminal=len(terminal))
    matrix = {}
    for method in sorted(methods):
        feature = next((name for name, prefixes in _GROUPS.items() if method.startswith(prefixes)), "other")
        row = matrix.setdefault(feature, {"feature": feature, **dict.fromkeys(evidence, 0)})
        for key, operations in evidence.items():
            row[key] += int(method in operations)
    return [matrix[k] for k in sorted(matrix)]
