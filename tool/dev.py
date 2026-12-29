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
    if args and args[0] == "architecture":
        from architecture import main as architecture
        return architecture(args[1:], root=ROOT, checkout=True)
    if args and args[0] == "contracts":
        from contracts import main as contracts
        return contracts(args[1:], root=ROOT, checkout=True)
    if args and args[0] == "metrics":
        from dev_metrics import main as metrics
        return metrics(args[1:])
    if args and args[0] == "warm":
        from warm import main as warm
        return warm(args[1:])
    configure_sdk()
    if (args and (args[0] in ("playground", "benchmark", "cli") or args[:2] == ["cache", "ensure"])
            and "--dry-run" not in args and "--help" not in args):
        from build_cache import maintain
        maintain(ROOT)
    if args and args[0] == "playground":
        from playground import main as playground
        return playground(args[1:])
    if args and args[0] in ("benchmark", "cli"):
        from terminal import launch
        return launch(args)
    if args and args[0] == "workspace":
        from workspaces import main as workspace
        return workspace(args[1:])
    if args and args[0] == "queue":
        from integration_queue import main as queue
        return queue(args[1:])
    if args and args[0] == "cache":
        from web_build import main as web_build
        return web_build(args[1:] or ["status"])
    from verification.cli import main as verify
    return verify(args)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
