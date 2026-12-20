"""Architecture checks that depend on related files or the previous schema."""
from collections import Counter

from architecture_rules import BACKUP, FRONTENDS, LIBRARIES, SCHEMA, Issue, Source, feature


def cycles(graph):
    """Strongly connected components with a cycle, without a recursion limit."""
    reverse = {key: set() for key in graph}
    for path, targets in graph.items():
        for target in targets:
            reverse[target].add(path)

    seen, order = set(), []
    for path in graph:
        stack = [(path, False)]
        while stack:
            node, closing = stack.pop()
            if closing:
                order.append(node)
            elif node not in seen:
                seen.add(node)
                stack.append((node, True))
                stack.extend((peer, False) for peer in graph[node] if peer not in seen)

    seen.clear()
    result = []
    for node in reversed(order):
        if node in seen:
            continue
        members, pending = [], [node]
        while pending:
            peer = pending.pop()
            if peer not in seen:
                seen.add(peer)
                members.append(peer)
                pending.extend(reverse[peer] - seen)
        if len(members) > 1 or node in graph[node]:
            result.append(sorted(members))
    return sorted(result)


def analyze(docs):
    issues = []
    catalog = {key for doc in docs.values() for key in doc.keys}
    crates = {doc.package: path for path, doc in docs.items()
              if doc.package and path.endswith("Cargo.toml")}
    cargo, dart, edges = {}, {}, Counter()
    for path, doc in docs.items():
        issues.extend(doc.issues)
        for missing in doc.migrations - docs.keys():
            issues.append(Issue(path, 1, "schema.missing", missing))
        for key in doc.messages.keys() - catalog:
            issues.append(Issue(path, doc.messages[key], "localization.missing", key))
        if doc.package:
            kind = "cargo" if path.endswith("Cargo.toml") else "pub"
            if kind == "cargo":
                cargo[doc.package] = doc.packages & crates.keys()
            for dep in doc.packages:
                edges[kind, doc.package, dep] += 1
        if path.endswith(".dart"):
            dart[path] = {peer for peer in doc.imports if peer in docs and peer.endswith(".dart")}
            owner = feature(path)
            if owner:
                for target in dart[path]:
                    peer = feature(target)
                    if peer and peer != owner:
                        edges["feature", owner, peer] += 1

    groups = []
    for kind, graph in (("cargo", cargo), ("dart", dart)):
        for members in cycles(graph):
            group = "\n".join(members)
            if kind == "cargo":
                issues.append(Issue(crates[members[0]], 1, "cargo.cycle", group))
            else:
                issues.append(Issue(members[0], 1, "dart.importCycle", group, "review"))
            groups.append({"kind": kind, "memberCount": len(members), "members": members[:8]})

    rows = [{"kind": kind, "source": src, "target": dest, "count": edges[kind, src, dest]}
            for kind, src, dest in sorted(edges)[:200]]
    kinds = Counter(kind for kind, _, _ in edges)
    workspace = (LIBRARIES | FRONTENDS) & crates.keys()
    dependencies = {
        "cargoEdges": kinds["cargo"], "pubEdges": kinds["pub"], "featureEdges": kinds["feature"],
        "featureImports": sum(n for (kind, _, _), n in edges.items() if kind == "feature"),
        "cargoCycles": sum(group["kind"] == "cargo" for group in groups),
        "dartCycles": sum(group["kind"] == "dart" for group in groups),
        "workspace": [{"source": src, "target": dest} for kind, src, dest in sorted(edges)
                      if kind == "cargo" and src in workspace and dest in workspace],
        "edgeCount": len(edges), "edges": rows, "cycleCount": len(groups), "cycles": groups[:20],
        "truncated": len(edges) > len(rows) or len(groups) > 20
                     or any(group["memberCount"] > 8 for group in groups),
    }
    return issues, dependencies


def changes(before, after):
    """Changes with a meaningful previous version, never guesses from a filename alone."""
    for path, doc in after.items():
        if doc.package:
            for package in doc.packages - before.get(path, Source()).packages:
                yield Issue(path, 1, "manifest.dependency", package, "review")

    old, new = before.get(SCHEMA, Source()), after.get(SCHEMA, Source())
    if old.schema is not None:
        if new.schema is None or new.schema < old.schema:
            yield Issue(SCHEMA, 1, "schema.regressed", "version")
        for path in old.migrations | new.migrations:
            if ((path in old.migrations) != (path in new.migrations)
                    or before.get(path, Source()).sql != after.get(path, Source()).sql):
                # The migration path is source-authored. Only emit a verified
                # repository path, never a joined include_str! argument.
                location = path if path in before or path in after else SCHEMA
                if new.schema == old.schema:
                    yield Issue(location, 1, "schema.unchanged", path)
                elif path in old.migrations:
                    yield Issue(location, 1, "schema.history", path, "review")

    old_magic = before.get(BACKUP, Source()).magic
    current_magic = after.get(BACKUP, Source()).magic
    if old_magic - current_magic:
        yield Issue(BACKUP, 1, "backup.compatibility", "removed")
