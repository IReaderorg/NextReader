"""Portable development entry point. Run from any working directory."""
import os
from pathlib import Path
import shutil
import sys

ROOT = Path(__file__).resolve().parents[1]


def configure_sdk():
    # Keep SDK discovery identical for direct, PowerShell and CI invocations.
    os.environ["PUB_HOSTED_URL"] = "https://pub.dev"
    for tool, candidates in (
        ("flutter", (Path.home() / "flutter/bin", Path.home() / "develop/flutter/bin")),
        ("nuget", (ROOT / ".local/nuget",)),
    ):
        if shutil.which(tool):
            continue
        for directory in candidates:
            if shutil.which(tool, path=str(directory)):
                os.environ["PATH"] = str(directory) + os.pathsep + os.environ.get("PATH", "")
                break


def main(args):
    configure_sdk()
    if args and args[0] in ("benchmark", "cli"):
        from terminal import launch
        return launch(args)
    if args and args[0] == "workspace":
        from workspaces import main as workspace
        return workspace(args[1:])
    if args and args[0] == "cache":
        from web_build import main as web_build
        return web_build(args[1:] or ["status"])
    from verification.cli import main as verify
    return verify(args)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
