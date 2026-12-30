"""Static call-site evidence. Registration by itself never implies client use."""
from collections import Counter
import posixpath
import re

from . import API, DART, MESSAGES, RPC, TERMINAL
from . import bindings
from .rust import Signature, camel, clean, compact, reachable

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
_IMPORT = re.compile(
    r"""import\s+['"][^'"]*\b(api_client(?:_io)?|generated/api|protected_providers)\.dart['"]"""
    r"""(?:\s+if\s*\(\s*dart\.library\.js_interop\s*\)\s*['"][^'"]+\.dart['"])?(?:\s+as\s+(\w+))?"""
)
_ERROR = re.compile(r'\bCliError::new\(\s*"([a-z]\w*)"')
_TESTS = ("engine/tests/", "engine/server/tests/", "app/test/", "app/integration_test/", "engine/cli/tests/")
_CLI = "engine/cli/src/"
_RESTORE = {
    "restore_backup_preview", "restore_backup_checked", "recover_legacy_preview",
    "recover_legacy_options", "recover_legacy_selected", "recover_legacy_checked",
    "recover_portable_options", "recover_portable_selected",
    "recover_portable_illustrated_options", "recover_portable_illustrated_selected",
}
_PROFILE = {"plugin_catalog": "plugin_catalog_for_profile",
            "wasm_fetch_repository_index": "wasm_fetch_repository_index_for_preview"}


def _private(name):
    return name.startswith(("kv_", "device_vault_")) or name in {
        "import_named_file", "restore_backup_job", "video_cast", "video_destination_control", "video_destination_revoke", "video_external",
        "peer_addresses", "peer_discover", "peer_start", "peer_status", "peer_receive", "peer_finish",
        "app_update_download", "app_update_install", "app_update_discard",
        # The desktop server opens its own WebView and captures on a local
        # toolbar gesture. HTTP clients may not submit HTML or grant a visit.
        "wasm_source_public_site", "wasm_book_page_begin_capture", "wasm_book_page_finish_capture",
        "wasm_chapter_page_begin_capture", "wasm_chapter_page_finish_capture",
        "speech_discover_authenticated",
        "personal_sync_web_dav_url", "personal_sync_web_dav",
        "webdav_source", "webdav_target", "webdav_upload", "webdav_preview", "webdav_finish",
        "import_cloud_credential", "tracking_import", "art_generate_authenticated", "art_available_models",
        "speech_authenticated", "speech_probe_authenticated",
    }


def _entries(text):
    matches = list(_ARM.finditer(text))
    for i, match in enumerate(matches):
        body = text[match.end():matches[i+1].start() if i+1 < len(matches) else len(text)]
        for name in _LABEL.findall(match[1]):
            yield name, match[2] or "", body


def _arms(text):
    """Keep delegated methods, shared branches and precondition guards together."""
    arms = {}
    for name, guard, body in _entries(text):
        arms[name] = arms.get(name, "") + guard + body
    for branch in re.finditer(r'if\s+method\s*==\s*"([a-z]\w*)"\s*\{([^{}]*)}', text):
        arms.setdefault(branch[1], branch[2])
    return arms


def _call(text):
    """Ignore Rust's optional trailing commas in multiline calls."""
    return compact(text).replace(",)", ")").rstrip(",")


def _denial(name):
    if name.startswith(("video_", "offline_media_", "offline_personal_", "wasm_video_")) or name in {
            "wasm_source_videos", "wasm_source_play_video", "wasm_source_video_preview", "close_video"}:
        return '"video.unsupported"'
    if name in {"wasm_source_access", "wasm_source_set_access", "wasm_revoke_access"}:
        return '"source.permission"'
    if name == "local_issue_counts":
        return '"diagnostics.unavailable"'
    if name.startswith("translation_subtitle_"):
        return "REJECTED"
    return None


def _registrations(text, counts, handlers, findings, path=RPC):
    """A TLS refusal must precede exactly one implementation in the same match."""
    blocked = set()
    for name, guard, body in _entries(text):
        error = None if path == RPC and name.startswith("translation_subtitle_") else _denial(name)
        if error and guard and name not in counts and name not in blocked:
            denial = f"Err({error}.into())"
            if compact(guard) == "ifstate.lan_tls.is_some()" and _call(body) in (denial, "{" + denial + "}"):
                blocked.add(name)
                continue
        if error and (name not in blocked or guard):
            findings.issue("missingDispatch", path, f"Keep the local-only guard before {name}.")
        counts[name] += 1
        handlers[name] = guard + body
    for name in sorted(blocked - counts.keys()):
        findings.issue("missingDispatch", path, f"Connect the guarded {name} operation to the engine.")


def _function(text, name):
    """Bound a named Rust function to its aligned closing brace."""
    start = re.search(r"(?m)^( *)(?:pub(?:\(\w+\))?\s+)?fn\s+" + name + r"\s*\(", text)
    if start:
        end = re.search(r"(?m)^" + start[1] + r"}\s*$", text[start.end():])
        if end:
            return text[start.start():start.end()+end.end()]
    return ""


def _documents(upload, block):
    """Only credit the same selected, bounded file handle on both browser transports."""
    def fn(name):
        return _call(_function(upload, name))

    entry, json, framed, execute = fn("parse"), fn("json"), fn("dispatch_document"), fn("execute")
    stage, decode = fn("stage"), fn("decode")
    if ('ifmethod.ends_with("_upload")&&letSome(document)=upload::Document::parse(method,params)?'
            '{returndocument.json(state,params);}' not in _call(block)
            or "Ok(Some(matchmethod{" not in entry or "_=>returnOk(None)" not in entry
            or 'self.execute(state,params,|limit|{lettext=value(params,"data")?' not in json
            or 'decode(text,limit)})' not in json
            or "stage(DecoderReader::new(data.as_bytes(),&BASE64),limit,None)" not in decode
            or "letdocument=Document::parse(method,params)?.ok_or(INVALID)?;" not in framed
            or '"previewId"=>!permits_review' not in framed or '"slots"=>!matches!(&document,' not in framed
            or "document.execute(state,params,|limit|stage(reader,limit,Some(length)))" not in framed
            or "letbound=length.unwrap_or(limit);ifbound>limit{returnErr(LIMIT.into());}" not in stage
            or "letmutfile=tempfile::tempfile().map_err(|_|STORAGE)?;" not in stage
            or "letmutbytes=0u64;letmutchunk=vec![0;64*1024];loop{letread=source.read(&mutchunk)" not in stage
            or "ifread==0{break;}bytes+=readasu64;ifletSome(length)=length{restore::job::upload(bytes,length)?;}"
               "file.write_all(&chunk[..read]).map_err(|_|STORAGE)?;}" not in stage
            or "source.take(bound+1)" not in stage or "ifbytes>limit{returnErr(LIMIT.into());}" not in stage
            or "iflength.is_some_and(|expected|bytes!=expected){returnErr(INVALID.into());}" not in stage
            or "file.rewind().map_err(|_|STORAGE)?;Ok(file)" not in stage or "matchself{" not in execute):
        return
    for name, guard, body in _entries(_function(upload, "parse")):
        if guard or not name.endswith("_upload"):
            continue
        arm = _call(body).removeprefix("{").removesuffix("}")
        if name == "import_upload":
            operation = fn("import")
            valid = (arm == "Self::Import" and "Self::Import=>import(state,params,open)" in execute
                     and 'letpath=name(params,"book.epub")?;' in operation
                     and "letfile=open(local::import_limit(&extension)?)?;" in operation
                     and "letbook=local::load_import_file(file,path)?;" in operation
                     and "encode(local::save_import(&state.db_path(),book).map_err(archive_error)?)" in operation)
        elif name == "storage_clear_books_upload":
            operation = fn("clear_books")
            valid = (arm == "Self::ClearBooks" and "Self::ClearBooks=>clear_books(state,params,open)" in execute
                     and 'ifrestore::legacy_path(name(params,"backup.nrb")?){returnErr("libraryClear.backup".into());}' in operation
                     and 'letpreview=super::opt_string(params,"previewId")?;' in operation
                     and "letfile=open(backup::MAX_FILEasu64).map_err(" in operation
                     and "encode(backup::clear_books(&state.db_path(),file,preview.as_deref())?)" in operation)
        elif name.removesuffix("_upload") in _RESTORE - bindings.ROUTE_ALIASES.keys():
            valid = ("Self::Restore(mode)=>restore_upload(state,params,mode,open)" in execute
                     and arm.startswith("Self::Restore(RestoreMode::"))
        else:
            continue
        if valid:
            yield name, arm


def _prepared_restore(upload, api, name, body, handlers):
    """Verify the mode on both entry points and the matching PreparedRestore branch."""
    def fn(source, operation):
        return _call(_function(source, operation))

    portable = name.startswith("recover_portable_")
    legacy = name.startswith("recover_legacy_")
    selected = name.endswith("_selected")
    applying = selected or name.endswith("_checked")
    wire = bindings.ROUTE_ALIASES.get(name, name)
    browser = _call(handlers.get(wire + "_upload", ""))
    route = _call(body)
    entry, uploaded, restore = (fn(upload, op) for op in ("restore_path", "restore_upload", "restore"))
    native = fn(api, name)
    modern = browser.startswith("Self::Restore(")
    if modern:
        if ('upload::restore_path(state,Path::new(&string(params,"path")?),upload::RestoreMode::' not in route
                or "letfile=ownership::open_guarded(path,OpenOptions::new().read(true))" not in entry
                or "letlimit=ifold{legacy::MAX_FILE_BYTES}else{backup::MAX_FILE};" not in uploaded
                or "letfile=open(limitasu64).map_err(|error|mode.upload_error(error))?;" not in uploaded
                or any("restore(state,file,old,mode)" not in adapter for adapter in (entry, uploaded))
                or any("mode.validate_format(old)?;" not in code for code in (entry, uploaded, restore))):
            return None
    elif (name == "recover_legacy_options"
          or "upload::restore_path(" not in route or "upload::restore_upload(state,params," not in browser
          or any("restore(state," not in adapter or ",mode)" not in adapter for adapter in (entry, uploaded))):
        return None
    if "PreparedRestore::read(file,old)" not in restore or "matchmode{" not in restore:
        return None
    review_id, selection = fn(upload, "preview_id"), fn(upload, "selection")
    extra = ""
    if portable:
        illustrated = "_illustrated_" in name
        factory = "illustrated" if illustrated else "portable"
        selector = factory + '(params,"{}",' + str(selected).lower() + ')?'
        prefix = "Illustrated" if illustrated else "Portable"
        operation = "portable_illustrated" if illustrated else "portable_missing"
        base = fn(upload, "portable")
        path = fn(api, "portable_recovery")
        if ("if!params.get(input).is_some_and(Value::is_string)" not in base
                or '"previewId"|"slots"=>!selected' not in base
                or "ifselected{let(id,slots)=Self::selection(params)?;Ok(Self::PortableSelected(id,slots))}"
                   "else{Ok(Self::PortableOptions)}" not in base
                or "PreparedRestore::path(path)" not in path or "ifrestore::legacy_path(path)" not in path):
            return None
        if illustrated:
            mapping = fn(upload, "illustrated")
            if ("matchSelf::portable(params,input,selected)?" not in mapping
                    or "Self::PortableSelected(id,slots)=>Ok(Self::IllustratedSelected(id,slots))" not in mapping
                    or "Self::PortableOptions=>Ok(Self::IllustratedOptions)" not in mapping):
                return None
        if selected:
            helper = fn(api, "selected_portable_recovery")
            if ("selected_portable_recovery(&path,&preview_id,&slots)" not in native
                    or "validate_preview_id(preview_id)?" not in helper or "portable_recovery(path)" not in helper):
                return None
        elif "portable_recovery(&path)" not in native:
            return None
        mode = prefix + ("Selected(id,slots)" if selected else "Options")
        operation = "confirm_" + operation + "_selected" if selected else operation + "_options"
    else:
        if "PreparedRestore::path(" not in native:
            return None
        prefix = "Recovery" if legacy else ""
        if selected:
            mode, selector, operation = "RecoverySelected(id,slots)", "recovery_selected(params)?", "confirm_missing_selected"
            if "let(id,slots)=Self::selection(params)?;Ok(Self::RecoverySelected(id,slots))" not in fn(upload, "recovery_selected"):
                return None
        elif applying:
            factory = "recovery_checked" if legacy else "checked"
            mode, selector = prefix + "Checked(id)", factory + "(params)?"
            operation = "confirm_missing" if legacy else "confirm"
            extra = fn(upload, factory)
            if "Self::" + prefix + "Checked(Self::preview_id(params)?)" not in extra:
                # Earlier revisions validated the ID inline in checked().
                if modern or legacy or "Self::Checked(id)" not in extra:
                    return None
                review_id = extra
        elif legacy and modern:
            options = name.endswith("_options")
            mode, selector = ("RecoveryOptions" if options else "RecoveryPreview"), "recovery_preview(params)?"
            operation = "missing_options" if options else "preview_missing"
            if ('matchparams.get("withChoices"){None|Some(Value::Bool(false))=>Ok(Self::RecoveryPreview),'
                    'Some(Value::Bool(true))=>Ok(Self::RecoveryOptions),' not in fn(upload, "recovery_preview")):
                return None
        else:
            mode = selector = prefix + "Preview"
            operation = "preview_missing" if legacy else "preview"
    path_mode = "upload::RestoreMode::" + selector.format("path")
    file_mode = "RestoreMode::" + selector.format("name")
    if (not route.endswith(path_mode + ")")
            or (browser != "Self::Restore(" + file_mode + ")" if modern else not browser.endswith("upload::" + file_mode + ")"))):
        return None
    branch = restore.partition("RestoreMode::" + mode + "=>")[2].split("RestoreMode::", 1)[0]
    if applying:
        if ("validate_preview_id(id)?" not in review_id or '.get("previewId")' not in review_id
                or modern and not portable and "validate_preview_id(&preview_id)?" not in native):
            return None
        extra += review_id
        if selected:
            if ('letid=Self::preview_id(params)?;' not in selection or '.get("slots")' not in selection
                    or "BASE64.decode(encoded)" not in selection or "Ok((id,slots))" not in selection):
                return None
            extra += selection
        suffix = ",slots" if selected else ""
        if ("." + operation + "(&db,id" + suffix + ")" not in branch
                or "." + operation + "(&db,&preview_id" + suffix + ")" not in native
                or "approved.apply()" not in native):
            return None
        if modern and (legacy or portable):
            if ("recover(approved)" not in branch or "letrecover=|approved:restore::ApprovedRecovery|" not in restore
                    or "approved.apply()" not in restore.partition("matchmode{")[0]):
                return None
        elif "approved.apply()" not in branch:
            return None
    elif not all("." + operation + "(&db)" in side for side in (native, branch)):
        return None
    return body + extra


def _overload(name, body):
    """The selector and the arguments passed to each engine branch must agree."""
    code = _call(body)
    if name in {"downloads_add", "downloads_exclude"}:
        return ('letupdate=ifmethod=="downloads_add"{api::downloads_add}else{api::downloads_exclude};'
                'snapshot(update(db,id,chapters)?)' in code)
    if name == "offline_media_start_episode":
        return ('ifparams.contains_key("episode"){letepisode=typed(params,"episode").map_err(|_|"video.invalid")?;'
                'encode(api::offline_media_start_episode(dir(),ticket,title,approved,incognito,episode)?)}'
                'else{encode(api::offline_media_start(dir(),ticket,title,approved,incognito)?)}' in code)
    if name in {"browse_opds_request", "import_opds_request"}:
        args = "url" if name == "browse_opds_request" else "url,format,title"
        plain = args if args == "url" else "db()," + args
        return ('matchopt_string(params,"operationId")?{Some(id)=>encode(api::' + name + '(db(),' + args
                + ',id)?),None=>encode(api::' + bindings.ROUTE_ALIASES[name] + '(' + plain + ')?),' in code)
    return False


def _profile_adapter(api, name, body):
    actual = _PROFILE.get(name, name)
    if actual == "plugin_catalog_for_profile":
        call = 'dir(),string(params,"url")?,bool_of(params,"consent")?'
        engine = "plugin_consent(consent)?;plugins::catalog_for_profile(&dir,&url)"
    else:
        call = 'dir(),string(params,"url")?'
        engine = "wasm_sources::fetch_repository_index_for_preview(&dir,&url)"
    return ("encode(api::" + actual + "(" + call + ")?)" in _call(body)
            and engine in _call(_function(api, actual)))


def _dispatch_module(files, path, findings):
    text = clean(files.get(path, "")).partition("#[cfg(test)]")[0]
    dispatch = _function(text, "dispatch")
    if path.endswith("/sources.rs"):
        if ("returninvoke(state,method,params,None);" not in _call(dispatch)
                or "query(dir,method,params,checked)" not in _call(_function(text, "invoke"))):
            return {}, ()
        dispatch = _function(text, "query")
    arms = _arms(dispatch)
    if path.endswith("/translation.rs"):
        code = _call(dispatch)
        registered = {}
        counts = Counter()
        _registrations(dispatch, counts, registered, findings, path)
        for key in counts:
            if counts[key] > 1:
                findings.issue("duplicateRoute", path, f"Keep a single registration for {key}.")
        name = "translation_subtitle_approve"
        # The HTTP owner rejects nonempty credentials before calling the
        # keyless engine operation. Never credit an unrelated "apiKey" string.
        denial = ('ifparams.get("apiKey").into_iter().chain(params.get("request").and_then(|v|v.get("apiKey")))'
                  '.any(|v|!v.is_null()&&v.as_str()!=Some("")){returnErr(REJECTED.into());}')
        branch = registered.get(name, "")
        if (denial in code.partition("matchmethod{")[0] and
                _call(branch) == 'encode(api::translation_subtitle_approve(db,typed(params,"revision").map_err(|_|REJECTED)?,'
                                 'String::new(),typed(params,"consent").map_err(|_|REJECTED)?)?)'):
            arms[name] = denial + branch
        else:
            arms.pop(name, None)
    return arms, _CLOSURE.findall(dispatch)


def routes(files, findings, api=None):
    """Only top-level RPC registration grants a browser route. Check that the
    selected dispatcher still has an implementation of the operation."""
    source = clean(files.get(RPC, ""))
    upload = clean(files.get("engine/server/src/rpc/upload.rs", "")).partition("#[cfg(test)]")[0]
    native = clean(files.get(API, ""))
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
            if "letrun:Handler=matchmethod{" in _call(registry) and _call(registry).endswith("Some(run)}"):
                _registrations(registry, counts, handlers, findings)
        if re.search(r"\bmod\s+upload\s*;", source) and "useupload::dispatch_document;" in compact(source):
            for name, mode in _documents(upload, block):
                counts[name] += 1
                handlers[name] = mode
        # An early return may handle a restricted inspection mode first.
        declarations = re.split(r"\bmatch\s+method\s*{", block)
        if len(declarations) > 1:
            _registrations(declarations[-1], counts, handlers, findings)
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
    operations = dict(handlers)
    for operation, route in bindings.ROUTE_ALIASES.items():
        if route in handlers:
            operations[operation] = handlers[route]
    for name, body in operations.items():
        closures = ()
        if delegated := re.search(r"\b(\w+)::dispatch\s*\(", body):
            module = delegated[1]
            args = "state,method,params" + (",None" if module == "sources" else "")
            if (not re.search(r"\bmod\s+" + module + r"\s*;", source)
                    or module + "::dispatch(" + args + ")" not in _call(body)):
                continue
            path = f"engine/server/src/rpc/{delegated[1]}.rs"
            if path not in modules:
                modules[path] = _dispatch_module(files, path, findings)
            branches, closures = modules[path]
            body = branches.get(name, "")
        linked = _CALL.findall(body)
        private.update(linked)
        if name in _RESTORE:
            body = _prepared_restore(upload, native, name, body, handlers)
            if body is None:
                continue
        elif name in bindings.ROUTE_ALIASES or name in {"downloads_add", "downloads_exclude"}:
            if not _overload(name, body):
                continue
        elif name in _PROFILE.values() or (name in _PROFILE and _function(native, _PROFILE[name])):
            if not _profile_adapter(native, name, body):
                continue
        elif name not in linked or "api::" + name + "(" not in compact(body):
            continue
        implemented.add(name)
        if api and name in api:
            expected = {camel(key) for key, _ in api[name].args} - bindings.CLIENT_PRIVATE
            expected -= bindings.LOCAL_ARGUMENTS.get(name, set())
            keys = set(_KEY.findall(body)) | {k for helper, k in closures if helper+"()" in body}
            if expected - keys:
                findings.issue("dispatchKeys", RPC, f"Check how {name} reads its named application arguments.")
    # A browser can only stream a backup. It must never invoke the native
    # path-taking operation or apply a file without the original preview.
    if {"restore_backup_preview", "restore_backup_checked"} <= implemented:
        framed = _call(_function(upload, "dispatch_document"))
        job = _call(_function(native, "restore_backup_job"))
        if ('"operationId"=>!matches!(&document,Document::Restore(RestoreMode::Preview|RestoreMode::Checked(_)))' in framed
                and 'letrun=||document.execute(state,params,|limit|stage(reader,limit,Some(length)));'
                    'ifletSome(id)=params.get("operationId"){if!restore::legacy_path(name(params,"backup.nrb")?)'
                    '{returnErr(INVALID.into());}restore::job::run(&state.db_path(),id.as_str().ok_or(INVALID)?,run)}'
                    'else{run()}' in framed
                and 'restore::job::run(&db,&operation_id,||{ifletSome(id)=preview_id{' in job
                and 'restore::validate_preview_id(&id)?;' in job
                and 'PreparedRestore::path(path)?.confirm(&db,&id)?.apply()?' in job
                and 'PreparedRestore::path(path)?.preview(&db)' in job):
            implemented.add("restore_backup_job")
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


def _io_adapters(files):
    """Only explicit IO selections are device-only. A filename is not evidence."""
    native, shared = set(), set()
    for path, text in files.items():
        if not path.startswith("app/lib/") or "dart" not in text:
            continue
        for statement in re.findall(r"(?m)^\s*(?:import|export)\s+([^;]+);", clean(text)):
            for condition, target in re.findall(r"""(?:if\s*\(([^)]*)\)\s*)?['"]([^'"]+\.dart)['"]""", statement):
                if target.startswith("package:"):
                    target = "app/lib/" + target.partition("/")[2]
                else:
                    target = posixpath.normpath(posixpath.join(posixpath.dirname(path), target))
                (native if condition.strip() == "dart.library.io" else shared).add(target)
    return native - shared


def _flutter(files, names, adapters, findings):
    calls, shared = set(), set()
    native = _io_adapters(files)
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
                shared.update(n for n in hits if path not in native or not _private(names[n]))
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
        route = bindings.ROUTE_ALIASES.get(name, name)
        adapter = adapters.get(camel(name))
        if adapter:
            web.add(name)
            bindings.compare(name, signature, adapter, findings)
            if name == "restore_backup_job":
                if not bindings.RESTORE_UPLOADS <= server or name not in implemented:
                    findings.issue("missingDispatch", RPC, "Require reviewed preview and checked upload paths for restore_backup_job.")
            elif route not in server:
                findings.issue("missingRoute", RPC, f"Review the HTTP adapter and explicit dispatch for {name}.")
        if route in server and name not in implemented:
            findings.issue("missingDispatch", RPC, f"Connect the registered {name} operation to the engine.")
    for name in sorted({m for _, methods, _ in adapters.values() for m in methods} - server):
        findings.issue("missingRoute", DART, f"Check the server registration for {name}.")
    bindings.generator(files, (api[n] for n in web), models, findings)
    responses = reachable((Signature(s.line, (), s.returns) for s in api.values()), models)
    for name, model in models.items():
        if name == "WasmRequestApproval":
            if model.flags != ("Deserialize",) or name in responses:
                findings.issue("serde", model.path, "Keep WasmRequestApproval strictly request-only.", model.line)
        elif len(model.flags) != 2:
            findings.issue("serde", model.path, f"Check both serialization directions for {name}.", model.line)

    methods = set(api)
    evidence = {
        "rust": methods,
        "nativeOnly": {m for m in methods if _private(m)},
        "http": {n for n in implemented & methods if bindings.ROUTE_ALIASES.get(n, n) in server
                 or n == "restore_backup_job" and bindings.RESTORE_UPLOADS <= server},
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
