"""Conservative compatibility checks against a caller-selected Git tree."""
from . import API, DART, RPC, TERMINAL, Findings, bindings, clients, rust


def _model(name, old, new, findings, previous_defaults, current_defaults):
    if old.kind != new.kind:
        findings.change("modelKindChanged", name, new.path, breaking=True)
        return
    if not old.strict and new.strict:
        findings.change("unknownFieldsRejected", name, new.path, breaking=True)
    enum = new.kind == "enum"
    for key in sorted(old.members.keys() | new.members.keys()):
        previous, current = old.members.get(key), new.members.get(key)
        member = f"{name}.{(previous or current).name}"
        if current is None:
            findings.change("variantRemoved" if enum else "fieldRemoved", member, new.path, breaking=True)
        elif previous is None:
            if enum:
                findings.change("variantAdded", member, new.path)
                findings.issue("unknownVariant", new.path,
                               f"Exercise older clients with the new {member} value before enabling it.",
                               new.line, warning=True)
            elif (current.type.startswith("Option<")
                  or (current.default and (name, key) in current_defaults)):
                # Non-null DTO fields can be absent on the wire only when both
                # serde and the generated HTTP reader explicitly handle omission.
                kind = "optionalFieldAdded" if current.type.startswith("Option<") else "defaultedFieldAdded"
                findings.change(kind, member, new.path)
                if old.strict:
                    findings.issue("strictReader", new.path,
                                   f"Older strict readers reject {member} unless this field is omitted.",
                                   new.line, warning=True)
            else:
                findings.change("requiredFieldAdded", member, new.path, breaking=True)
        elif (previous.type != current.type or previous.name != current.name
              or previous.default and not current.default
              or (name, key) in previous_defaults and (name, key) not in current_defaults
              or set(previous.aliases) - set(current.aliases)):
            findings.change("variantChanged" if enum else "fieldChanged", member, new.path, breaking=True)
    # Native enum indices are positional, even when JSON uses variant names.
    if enum and list(new.members)[:len(old.members)] != list(old.members) and old.members.keys() <= new.members.keys():
        findings.issue("enumOrder", new.path, f"Keep the existing {name} variant order when staging clients.",
                       new.line, warning=True)


def _set_changes(before, after, label, path, findings):
    for name in sorted(before-after):
        findings.change(label+"Removed", name, path, breaking=True)
    for name in sorted(after-before):
        findings.change(label+"Added", name, path)


def compare(old, files, api, models, findings):
    previous = Findings()
    before = rust.functions(old.get(API, ""), previous)
    types = rust.models(old, before, previous)
    _set_changes(before.keys(), api.keys(), "operation", API, findings)
    for name in sorted(before.keys() & api.keys()):
        old_fn, new_fn = before[name], api[name]
        if old_fn.returns != new_fn.returns or old_fn.args != new_fn.args:
            findings.change("signatureChanged", name, API, breaking=True)
    previous_defaults = bindings.response_defaults(old)
    current_defaults = bindings.response_defaults(files)
    for name in sorted(types.keys() & models.keys()):
        _model(name, types[name], models[name], findings, previous_defaults, current_defaults)

    prior = clients.routes(old, previous)
    current = clients.routes(files, Findings())
    _set_changes(prior[0], current[0], "httpRoute", RPC, findings)
    _set_changes(prior[1], current[1], "terminalRoute", TERMINAL, findings)
    web = bindings.adapters(old.get(DART, ""), previous)
    latest = bindings.adapters(files.get(DART, ""), Findings())
    _set_changes(web.keys(), latest.keys(), "webAdapter", DART, findings)
    if previous.counts["errors"]:
        findings.issue("baseUnsupported", API, "Review unsupported declarations in the comparison tree.")
