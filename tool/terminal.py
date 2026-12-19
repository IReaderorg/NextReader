"""Build the independent CLI with the workspace toolchain and launch that exact artifact."""
import json
import os
from pathlib import Path
import subprocess
import sys

ENGINE = Path(__file__).resolve().parents[1] / "engine"


def executable(lines):
    artifact = None
    for line in lines:
        try:
            event = json.loads(line)
        except (ValueError, UnicodeError):
            continue
        target = event.get("target", {})
        if (event.get("reason") == "compiler-artifact" and target.get("name") == "nextreader"
                and target.get("kind") == ["bin"] and event.get("executable")):
            artifact = Path(event["executable"])
    if not artifact or not artifact.is_absolute() or not artifact.is_file():
        raise OSError("Cargo did not produce the requested executable.")
    return artifact


def build(*, release):
    command = ["cargo", "build", "--locked", "--jobs", "3", "-p", "nextreader_cli",
               "--bin", "nextreader", "--message-format=json-render-diagnostics"]
    key = None
    if release:
        command.append("--release")
    elif Path(os.getenv("NEXTREADER_DEV_HOME", "")).is_relative_to(ENGINE.parent / ".local/workspaces"):
        import warm_inputs
        try:
            key = warm_inputs.inputs(ENGINE.parent)
        except (OSError, ValueError, RecursionError):
            pass  # An optional receipt must not break ordinary commands.
    with subprocess.Popen(command, cwd=ENGINE, stdout=subprocess.PIPE) as cargo:
        artifact = executable(cargo.stdout)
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
