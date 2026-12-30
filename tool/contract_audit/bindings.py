"""Verify generator inputs and compare owned interface declarations."""
import ast
from dataclasses import asdict
import hashlib
import json
import re

from . import APP, BRIDGE, DART, ENGINE, GENERATOR, STAMP
from .rust import camel, clean, compact, dart_type, parts, reachable, Signature

# These requests extend an established wire operation with explicit fields.
# Both ends must agree on the discriminator and the selected Rust entry point.
ROUTE_ALIASES = {
    "browse_opds_request": "browse_opds",
    "import_opds_request": "import_opds",
    "recover_legacy_options": "recover_legacy_preview",
    "offline_media_start_episode": "offline_media_start",
}
CLIENT_PRIVATE = {"db", "dir", "dbPath"}
# A native path becomes the selected blob. The framed transport has a
# separate route for application of a previously reviewed preview.
RESTORE_UPLOADS = {"restore_backup_preview_upload", "restore_backup_checked_upload"}
LOCAL_ARGUMENTS = {"backup_library_to_folder": {"directory", "stageForAndroid"}}
_DART_FN = re.compile(r"^Future<([\w?<> ,]+)>\s+(\w+)\s*\(([^)]*)\)", re.M)
_HELPER = re.compile(r"^Map<String,\s*dynamic>\s+(_\w+)\s*\([^)]*\)\s*=>\s*{([^}]*)};", re.M)
_KEY = re.compile(r"""['"](\w+)['"]\s*:""")
_METHOD = re.compile(r"""(?:\bhttpApiClient\s*\.\s*call|\b_\w+)\s*\(\s*['"]([a-z]\w*)['"]""")


def _paths(script):
    """Read only the literal generator module names. Never import project code."""
    def relative(expr):
        if isinstance(expr, ast.Name) and expr.id == "GENERATED":
            return []
        if (isinstance(expr, ast.BinOp) and isinstance(expr.op, ast.Div)
                and isinstance(expr.right, ast.Constant)
                and isinstance(expr.right.value, str)):
            return relative(expr.left) + [expr.right.value]
        raise ValueError("Generator inputs must be literal names")
    for node in ast.parse(script).body:
        if (isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)
                and node.targets[0].id == "SOURCES" and isinstance(node.value, (ast.List, ast.Tuple))):
            return ["/".join(relative(expr)) for expr in node.value.elts]
    raise ValueError("Missing generator manifest")


def response_defaults(files):
    """Only literal, per-field fallbacks from the HTTP model generator count."""
    try:
        for node in ast.parse(files.get(GENERATOR, "")).body:
            if (isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name)
                    and node.targets[0].id == "RESPONSE_DEFAULTS"):
                values = ast.literal_eval(node.value)
                return {(model, key): fallback for model, fields in values.items()
                        for key, fallback in fields.items()
                        if isinstance(fallback, str) and fallback.strip() not in ("", "null")}
    except (AttributeError, ValueError, TypeError, SyntaxError, RecursionError):
        pass
    return {}


def _version(source):
    found = re.search(r'(?m)^\s*flutter_rust_bridge\s*[:=]\s*'
                      r'(?:{[^\n]*?\bversion\s*=\s*)?["\x27]?=?(\d+\.\d+\.\d+)', source)
    return found[1] if found else None


def _digest(obj):
    contents = json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=True)
    return hashlib.sha256(contents.encode("ascii")).hexdigest()


def stamp(files, api, models):
    """Stable across checkout locations, line endings and function bodies."""
    functions = {name: (sig.args, sig.returns) for name, sig in api.items()}
    types = {name: (m.path, m.kind, m.flags, m.strict, [asdict(f) for f in m.members.values()])
             for name, m in models.items()}
    native = (functions, types, files.get(BRIDGE), _version(files.get(ENGINE, "")),
              _version(files.get(APP, "")))
    return {"version": 1, "owner": "omnira.contracts", "algorithm": "sha256",
            "rust": _digest(native), "http": _digest(files.get(GENERATOR, ""))}


def freshness(files, expected, findings, required):
    if STAMP not in files:
        findings.issue("missingStamp", STAMP, "Record generator inputs after successful generation.",
                       warning=not required)
        return {"status": "missing"}
    try:
        actual = json.loads(files[STAMP])
    except ValueError:
        actual = None
    if actual != expected:
        findings.issue("staleStamp", STAMP, "Regenerate the native and HTTP models and refresh the input stamp.")
        return {"status": "stale"}
    return {"status": "current"}


def generator(files, needed, models, findings):
    app, engine = (_version(files.get(path, "")) for path in (APP, ENGINE))
    if not app or not engine or app != engine:
        findings.issue("versionSkew", APP, "Pin the same bridge version in the Rust and Flutter manifests.")
    if not re.search(r"(?m)^\s*rust_input:\s*crate::api\s*$", files.get(BRIDGE, "")):
        findings.issue("bridgeConfig", BRIDGE, "Bind the application API explicitly.")
    try:
        paths = _paths(files.get(GENERATOR, ""))
    except (ValueError, SyntaxError, RecursionError):
        findings.issue("generatorManifest", GENERATOR, "Declare static HTTP model input modules.")
        return
    if len(set(paths)) != len(paths):
        findings.issue("duplicateSource", GENERATOR, "List each HTTP input module once.")
    needed_types = reachable(needed, models)
    for path in sorted({m.path for n, m in models.items() if n in needed_types}):
        module = path.removeprefix("engine/src/").removesuffix(".rs").removesuffix("/mod")
        if module+".dart" not in paths:
            findings.issue("modelSource", path, f"Include {module} in the HTTP generator inputs.")


def _type(value):
    return re.sub(r"\b(?:Uint8|Uint32|Int32)List\b", "List<int>", compact(value))


def _wire_return(returns, body, methods):
    """Distinguish a missing method on an older server from a nullable payload."""
    result = _type(returns)
    if not result.endswith("?") or len(methods) != 1:
        return result
    method = next(iter(methods))
    success, sep, handler = body.partition("on RpcFailure catch (error)")
    if not sep or success.count("return ") != 1 or "return null" in success:
        return result
    # Match the exact missing-method error. Other transport failures must escape.
    missing = f'"unknown RPC method \'{method}\'"'
    if missing not in handler:
        return result
    guard = compact(handler.replace(missing, "MISSING"))
    test = "error.message!=MISSING"
    extra = ""
    if method == "speech_cache_chapter":
        test = "review!=null||" + test
    if method == "speech_cache_reviewed_plan":
        extra = "if(approval!=null)throwconstRpcFailure('speech.stale');"
    if guard not in ("{if(" + test + ")" + fail + extra + "returnnull;}}"
                     for fail in ("rethrow;", "{rethrow;}")):
        return result
    # Only a mandatory, typed success decoder may use that fallback.
    value = compact(success)
    payload = result[:-1]
    if f"await httpApiClient.call('{method}'" not in success:
        return result
    if payload.startswith("List<"):
        item = payload[5:-1]
        if ("return_many(" in value and f",{item}.fromJson" in value
                or item == "int" and "returnUint32List.fromList(values.cast<int>());" in value
                or item == "String" and "returnList<String>.unmodifiable(values.cast<String>());" in value):
            return payload
    elif (f"return_one<{payload}>(" in value or "return_one(" in value) and f",{payload}.fromJson" in value:
        return payload
    return result


def adapters(source, findings):
    text = clean(source)
    helpers = {m[1]: set(_KEY.findall(m[2])) for m in _HELPER.finditer(text)}
    boundaries = [m.start() for m in re.finditer(r"^(?:Future<|Map<String,\s*dynamic>\s+_)", text, re.M)]
    result = {}
    for match in _DART_FN.finditer(text):
        returns, name, args = match.groups()
        if name.startswith("_"):
            continue
        line = text.count("\n", 0, match.start())+1
        if name in result:
            findings.issue("duplicateAdapter", DART, f"Keep a single HTTP adapter for {name}.", line)
        end = next((pos for pos in boundaries if pos >= match.end()), len(text))
        body = text[match.end():end]
        # An unconditional device-only error is not an HTTP implementation.
        # A caller sharing this stub on web must still fail missingAdapter.
        if compact(body) == "=>Future.error(UnsupportedError('import.deviceOnly'));":
            continue
        fields = []
        for field in parts(args.strip().strip("{}")):
            parameter = field.removeprefix("required ").rsplit(None, 1)
            if len(parameter) == 2:
                ty, key = parameter
                fields.append((key, _type(ty)))
        keys = set(_KEY.findall(body))
        for helper, extra in helpers.items():
            if helper+"(" in body:
                keys.update(extra)
        methods = set(_METHOD.findall(body))
        if name == "restoreBackupJob":
            wire = compact(body)
            if ("finalmethod=previewId==null?'restore_backup_preview_upload':'restore_backup_checked_upload';" in wire
                    and "HttpApiClient._frame(method,{'name':'snapshot.backup','operationId':operationId,"
                    "'previewId':?previewId,},Uint8List(0))" in wire
                    and "awaituploadBackupBlob(httpApiClient.baseUrl,path,header)" in wire
                    and "previewId==null?RestorePreview.fromJson(result):RestorePreview(" in wire
                    and "report:RestoreReport.fromJson(result),previewId:previewId," in wire):
                methods.update(RESTORE_UPLOADS)
                # The colon of Dart's conditional is not a request key.
                keys.discard("restore_backup_preview_upload")
        if name == "recoverLegacyOptions" and "'withChoices':true" not in compact(body):
            findings.issue("requestKeys", DART, "Require a recovery preview with choices.", line)
        result[name] = (Signature(line, tuple(fields), _wire_return(returns, body, methods)), methods, keys)
    return result


def compare(name, rust, adapter, findings):
    dart, methods, keys = adapter
    args = {camel(key): dart_type(t) for key, t in rust.args}
    route = ROUTE_ALIASES.get(name, name)
    if (methods != RESTORE_UPLOADS if name == "restore_backup_job"
            else route not in methods or (route != name and methods != {route})):
        findings.issue("method", DART, f"Route {camel(name)} to its named operation.", dart.line)
    if dart_type(rust.returns) != dart.returns:
        findings.issue("response", DART, f"Align the response type of {name} with Rust.", dart.line)
    if args != dict(dart.args):
        findings.issue("parameters", DART, f"Align the parameters of {name} with Rust.", dart.line)
    expected = args.keys() - CLIENT_PRIVATE - LOCAL_ARGUMENTS.get(name, set())
    if name == "recover_legacy_options":
        expected.add("withChoices")
    if name == "restore_backup_job":
        expected = (expected - {"path"}) | {"name"}
    if expected != keys:
        findings.issue("requestKeys", DART, f"Check the named request fields and server-owned paths for {name}.", dart.line)
