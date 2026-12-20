"""Read the current sources and changed base blobs once, without following links."""
from pathlib import PurePosixPath
import subprocess

from architecture_rules import inspect
from contract_audit import API
from contract_audit.sources import comparison_tree, git, historical_blobs, owned_path, read_files


# Keep generated and vendor trees out of Git comparisons as well as file reads.
PATHS = tuple(":(top,glob)" + pattern for pattern in (
    "app/lib/**/*.dart", "app/pubspec.yaml", "tool/l10n/nextreader/*.json",
    API, "engine/Cargo.toml", "engine/*/Cargo.toml",
    "engine/src/domain.rs", "engine/src/domain/**/*.rs",
    "engine/src/data/sqlite.rs", "engine/src/data/backup.rs", "engine/src/data/**/*.sql",
    "engine/cli/src/**/*.rs", "engine/server/src/**/*.rs",
)) + tuple(":(top,exclude,glob)" + pattern for pattern in (
    "app/lib/bridge/**", "**/generated/**", "**/frb_generated*", "**/*.g.dart",
    "**/*.freezed.dart", "**/wire_models.dart", "**/build/**", "**/fixtures/**",
    "**/tests/**", "**/tests.rs", "**/target/**", "**/vendor/**",
))


class MissingBase(ValueError):
    """The requested revision cannot be compared."""


def relative(path):
    return (isinstance(path, str) and 0 < len(path) <= 300 and path.isprintable()
            and not path.startswith("/") and "\\" not in path and ":" not in path
            and not {"", ".", ".."}.intersection(path.split("/")))


def allowed(path):
    if not relative(path):
        raise ValueError("Invalid source path")
    file = PurePosixPath(path.casefold())
    if ({"tests", "target", "vendor", "generated", "playground", "fixtures",
         "preview", "build", "wire_models.dart"}.intersection(file.parts)
            or path.startswith(("app/lib/bridge/", "app/lib/preview.", "app/lib/preview_",
                                "engine/source_examples/"))
            or file.name.startswith("frb_generated")
            or file.name.endswith((".g.dart", ".freezed.dart", "_test.dart"))
            or file.name == "tests.rs"):
        return False
    if not owned_path(path):
        raise ValueError("Unsupported source path")
    return True


def files(root, *args):
    return git(root, *args, "-z", "--", *PATHS).decode().split("\0")[:-1]


def current(root):
    untracked = set(files(root, "ls-files", "--others", "--exclude-standard"))
    paths = untracked.union(files(root, "ls-files", "--cached"))
    sources = read_files(root, sorted(path for path in paths if allowed(path)))
    return {path: inspect(path, text) for path, text in sources.items()}, untracked


def snapshots(root, base):
    try:
        tree = comparison_tree(root, base, unborn=True)
    except (ValueError, subprocess.CalledProcessError) as error:
        raise MissingBase from error
    after, untracked = current(root)
    if not tree:
        return {}, after, {}, tree
    before = {path: doc for path, doc in after.items() if path not in untracked}
    history, renames = [], {}
    changes = iter(files(root, "diff", "--no-ext-diff", "--no-textconv", "--name-status",
                         "--find-renames=40%", "--diff-filter=ADMRT", tree))
    for status in changes:
        old = next(changes)
        path = next(changes) if status.startswith("R") else old
        before.pop(path, None)
        if status != "A" and allowed(old):
            history.append(old)
            if status.startswith("R") and allowed(path):
                renames[old] = path

    # Read only changed/deleted originals. Git's pathspecs above exclude generated
    # bindings even from rename detection. Reuse unchanged token summaries.
    if history:
        # Keep each argument list below Windows' command line length limit.
        entries = b"".join(git(root, "--literal-pathspecs", "ls-tree", "-l", "-z", tree, "--",
                               *history[i:i+64]) for i in range(0, len(history), 64))
        for path, text in historical_blobs(root, entries).items():
            before[path] = inspect(path, text)
    return before, after, renames, tree
