"""Build the independent CLI with the workspace toolchain and launch that exact artifact."""
import json
import os
from pathlib import Path
import subprocess
import sys

ENGINE = Path(__file__).resolve().parents[1] / "engine"


def executable(lines, name="nextreader"):
    artifact = None
    for line in lines:
        try:
            event = json.loads(line)
        except (ValueError, UnicodeError):
            continue
        target = event.get("target", {})
        if (event.get("reason") == "compiler-artifact" and target.get("name") == name
                and target.get("kind") == ["bin"] and event.get("executable")):
            artifact = Path(event["executable"])
    if not artifact or not artifact.is_absolute() or not artifact.is_file():
        raise OSError("Cargo did not produce the requested executable.")
    return artifact


def release_roots():
    """Map the more specific Rust paths last so a nested checkout wins."""
    home = Path.home()
    cargo = ENGINE / (os.getenv("CARGO_HOME") or home / ".cargo")
    target = ENGINE / (os.getenv("CARGO_TARGET_DIR") or os.getenv("CARGO_BUILD_TARGET_DIR") or "target")
    roots = {}
    for root, name in ((home, "home"), (ENGINE.parent, "src"), (cargo, "cargo"), (target, "target")):
        for path in (root, root.resolve()):
            if "\x1f" in str(path):
                raise OSError("Invalid Rust build root.")
            if path != path.parent:
                roots[path] = name
    return dict(sorted(roots.items(), key=lambda pair: len(str(pair[0]))))


def release_environment(command):
    """Keep machine paths out of panic locations, retaining the caller's compiler flags."""
    env = os.environ.copy()
    remaps = [f"--remap-path-prefix={path}={label}" for path, label in release_roots().items()]
    encoded = env.get("CARGO_ENCODED_RUSTFLAGS")
    if encoded is None:
        flags = env.get("RUSTFLAGS")
        if flags is None and any(k.startswith("CARGO_TARGET_") and k.endswith("_RUSTFLAGS") for k in env):
            target = env.get("CARGO_BUILD_TARGET")
            if not target:
                report = subprocess.check_output([env.get("RUSTC") or "rustc", "-vV"],
                                                 cwd=ENGINE, text=True)
                target = next((s[6:].strip() for s in report.splitlines() if s.startswith("host: ")), None)
                if not target:
                    raise OSError("Cannot determine the native Rust target.")
            flags = env.get(f"CARGO_TARGET_{target.upper().replace('-', '_')}_RUSTFLAGS")
        if flags is None and "CARGO_BUILD_RUSTFLAGS" not in env:
            # Cargo appends config arrays. Keep existing flags from Cargo config files.
            command.extend(["--config", "build.rustflags=" + json.dumps(remaps, ensure_ascii=False)])
            return env
        encoded = "\x1f".join((flags if flags is not None else env["CARGO_BUILD_RUSTFLAGS"]).split())
    env["CARGO_ENCODED_RUSTFLAGS"] = "\x1f".join(([encoded] if encoded else []) + remaps)
    return env


def build(*, release, source=False):
    name = "nextreader-source" if source else "nextreader"
    package = "nextreader_source_cli" if source else "nextreader_cli"
    command = ["cargo", "build", "--locked", "--jobs", "3", "-p", package,
               "--bin", name, "--message-format=json-render-diagnostics"]
    key = None
    if release:
        command.append("--release")
    elif Path(os.getenv("NEXTREADER_DEV_HOME", "")).is_relative_to(ENGINE.parent / ".local/workspaces"):
        import warm_inputs
        try:
            key = warm_inputs.inputs(ENGINE.parent)
        except (OSError, ValueError, RecursionError):
            pass  # An optional receipt must not break ordinary commands.
    env = release_environment(command) if release else None
    with subprocess.Popen(command, cwd=ENGINE, stdout=subprocess.PIPE, env=env) as cargo:
        artifact = executable(cargo.stdout, name)
        if cargo.wait():
            raise OSError("CLI build failed.")
        if key:
            try:
                warm_inputs.remember(ENGINE.parent, artifact, key)
            except (OSError, ValueError, RecursionError):
                pass
        return artifact


def launch(args):
    task, *options = args
    if task == "benchmark":
        if not options or (options[0].startswith("-") and "--help" not in options and "-h" not in options):
            options.insert(0, "all")
        options.insert(0, task)
    try:
        binary = build(release=task == "benchmark")
        # Inherit the caller's directory and stdio. Never interpret CLI
        # arguments as Cargo flags, paths to executables or shell commands.
        return subprocess.call([binary, *options])
    except KeyboardInterrupt:
        return 130
    except OSError:
        error = {"code": "unavailable", "message": "Could not build or start the CLI.",
                 "hint": "Check the pinned Rust toolchain and the Cargo diagnostics."}
        if "--json" in options:
            print(json.dumps({"version": 1, "command": "build", "ok": False, "error": error}))
        else:
            print(error["message"], error["hint"], file=sys.stderr)
        return 7
