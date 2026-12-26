"""Expand a feature selection into a bounded, ordered list of project commands."""
from dataclasses import dataclass
from pathlib import Path
import shutil

from .scopes import Selection
from .resources import groups


@dataclass(frozen=True)
class Step:
    key: str
    argv: tuple[str, ...]
    cwd: str = "."
    requires: tuple[str, ...] = ()
    unavailable: str | None = None

    def describe(self):
        argv = list(self.argv)
        if "-Device" in argv:
            argv[argv.index("-Device") + 1] = "<device>"
        result = {"id": self.key, "cwd": self.cwd, "argv": argv}
        result["resources"] = list(groups(self.key))
        if self.requires:
            result["requires"] = list(self.requires)
        if self.unavailable:
            result["unavailable"] = self.unavailable
        return result


@dataclass
class Plan:
    level: str
    selection: Selection
    steps: list[Step]

    @property
    def fallback(self):
        return self.selection.fallback

    @property
    def reasons(self):
        return sorted(self.selection.reasons)

    def describe(self):
        return {"level": self.level, "features": sorted(self.selection.features),
                "reasons": self.reasons, "fallback": self.fallback,
                "checks": [step.describe() for step in self.steps]}


def _targets_exist(root: Path, selection: Selection):
    tests = root / "engine/tests"
    for name in selection.rust:
        if not ((tests / f"{name}.rs").is_file() or (tests / name / "main.rs").is_file()):
            return False
    for name in selection.flutter:
        target = root / "app/test" / name
        if target.is_symlink() or not (target.is_file() or
                                      (target.is_dir() and any(target.rglob("*_test.dart")))):
            return False
    return True


def _select(root, args, paths, level):
    selection = Selection()
    gates = selection.gates
    for path in paths:
        selection.changed(path)
    if args.changed and not paths:
        selection.reasons.add("No changed files were found against the selected base.")
    for feature in args.feature:
        selection.add(feature)
    if selection.features:
        selection.reasons.add("Feature ownership and related callers include " +
                              ", ".join(sorted(selection.features)) + ".")
    if level == "feature":
        for owner in sorted(selection.features):
            selection.add(owner)
        if selection.rust or selection.flutter:
            gates.add("contracts")
    if args.suites:
        selection.reasons.add("Explicit suites include " + ", ".join(sorted(args.suites)) + ".")
    if args.rust:
        gates.add("all_rust")
    if args.flutter:
        gates.add("all_flutter")
    if args.native or args.integration:
        gates.add("native")
    if args.web or args.integration:
        gates.update(("web", "contracts"))
    if level in ("milestone", "release"):
        gates.update(("all_rust", "all_flutter", "native", "web", "tools",
                      "contracts", "localization", "lan"))
        selection.reasons.add("Complete workspace, platform, contract and tooling verification.")
    if level == "release":
        gates.update(("android", "packaging", "performance"))
    if "contracts" in gates:
        selection.flutter.add("bridge/http_api_test.dart")
        selection.reasons.add("Contract checks cover the model generator, HTTP client and Rust server.")
    if not _targets_exist(root, selection):
        selection.broaden("An expected test target is missing. Run broad checks and review ownership.")
    return selection


def _rust(steps, selection, verify):
    gates = selection.gates
    workspace = "all_rust" in gates
    packages = set()
    if "contracts" in gates:
        packages.add("nextreader_server")
    if "source_host" in gates or "cli" in gates:
        packages.update(("nextreader_source_host", "nextreader_source_sdk", "nextreader_source_cli"))
    if "cli" in gates:
        packages.add("nextreader_cli")
    if selection.rust:
        packages.add("nextreader_engine")
    if not workspace and not packages:
        return
    locked = ("--locked", "--jobs", "3")
    fixture = "source_examples/fixture_novel"
    steps.append(Step("rust.fixture", (
        "cargo", "build", "--manifest-path", f"{fixture}/Cargo.toml",
        "--target", "wasm32-unknown-unknown", "--target-dir", f"{fixture}/target",
        "--release", *locked,
    ), "engine"))
    if verify:
        steps.append(Step("rust.format", ("cargo", "fmt", "--all", "--", "--check"), "engine"))
        lint = ["--workspace"] if workspace else [
            item for package in sorted(packages) for item in ("-p", package)
        ]
        steps.append(Step("rust.clippy", (
            "cargo", "clippy", *lint, *locked, "--all-targets", "--", "-D", "warnings",
        ), "engine"))
    if workspace:
        steps.append(Step("rust.test", ("cargo", "test", "--workspace", *locked),
                          "engine", ("rust.fixture",)))
    else:
        if selection.rust:
            integration = [arg for target in sorted(selection.rust) for arg in ("--test", target)]
            steps.append(Step("rust.test", (
                "cargo", "test", "-p", "nextreader_engine", *locked, "--lib", *integration,
            ), "engine", ("rust.fixture",)))
        for name, package in (("server", "nextreader_server"), ("sources", "nextreader_source_host"),
                              ("sdk", "nextreader_source_sdk"), ("source-cli", "nextreader_source_cli"),
                              ("cli", "nextreader_cli")):
            if package in packages:
                steps.append(Step(name + ".test", ("cargo", "test", "-p", package, *locked),
                                  "engine", ("rust.fixture",)))
    if "lan" in gates:
        steps.append(Step("server.build", (
            "cargo", "build", "-p", "nextreader_server", *locked,
        ), "engine"))
        steps.append(Step("web.lan", (
            "python", "-B", "../tool/test_lan.py", "<cargo-target>/debug/nextreader-server",
        ), "engine", ("server.build",)))


def _flutter(root, steps, selection, verify):
    gates = selection.gates
    full = "all_flutter" in gates
    if not (full or selection.flutter or gates & {"web", "android"}):
        return
    tests = ["test"] if full else ["test/" + item for item in sorted(selection.flutter)]
    steps.append(Step("flutter.pub", ("flutter", "pub", "get", "--enforce-lockfile"), "app"))
    requires = ("flutter.pub",)
    if verify:
        libraries = sorted({
            "lib/features/" + name for name in selection.features
            if (root / "app/lib/features" / name).is_dir()
        })
        if "shelf" in selection.features or "backup" in selection.features:
            libraries.append("lib/features/library")
        if "playground" in selection.features:
            libraries.append("playground")
        targets = sorted(set(libraries + tests))
        if full or not libraries:
            targets = ["lib", "hook", "test", "integration_test", "playground"]
        steps.append(Step("flutter.format", (
            "dart", "format", "--output=none", "--set-exit-if-changed", *targets,
        ), "app", requires))
        steps.append(Step("flutter.analyze", (
            "flutter", "analyze", "--no-pub", *([] if full else targets),
        ), "app", requires))
    if tests:
        steps.append(Step("flutter.test", (
            "flutter", "test", "--no-pub", "--concurrency=3",
            "--reporter", "expanded", *tests,
        ), "app", requires))
    if "web" in gates:
        # Release builds regenerate Flutter's plugin list without test plugins.
        mode = ("--release",) if "packaging" in gates else ("--no-pub", "--debug", "--no-wasm-dry-run")
        steps.append(Step("web.build", ("flutter", "build", "web", *mode),
                          "app", requires))


def _platforms(steps, selection, windows, device):
    gates = selection.gates
    shell = "pwsh" if shutil.which("pwsh") or not windows else "powershell.exe"
    ps = (shell, "-NoProfile", "-NonInteractive", "-File")
    native = (*ps, "tool/dev.ps1", "native")
    if "native" in gates:
        if device and device.lower() != "windows":
            steps.append(Step("native.android", (*native, "-Device", device)))
        if not device or device.lower() == "windows" or "lan" in gates:
            unavailable = None if windows else "Windows native integration requires a Windows runner."
            steps.append(Step("native.windows", native, unavailable=unavailable))
    if "android" in gates:
        mode = ("--release",) if "packaging" in gates else ("--no-pub", "--debug")
        steps.append(Step("android.build", (
            "flutter", "build", "apk", *mode, "--target-platform", "android-arm64",
        ), "app", ("flutter.pub",)))
        gradle = "gradlew.bat" if windows else "./gradlew"
        steps.append(Step("android.unit", (gradle, ":app:testDebugUnitTest", "--no-daemon"),
                          "app/android", ("android.build",)))
    if "packaging" in gates:
        steps.append(Step("android.package", (
            *ps, "tool/check-android-package.ps1", "-Apk",
            "app/build/app/outputs/flutter-apk/app-release.apk", "-Arm64Release",
        ), requires=("android.build",)))
        if windows:
            steps.append(Step("windows.package", (
                "flutter", "build", "windows", "--release",
            ), "app", ("flutter.pub",)))
    if "performance" in gates:
        steps.append(Step("performance.regression", (
            "python", "-B", "tool/dev.py", "benchmark", "baseline", "compare", "--json",
        )))


def build_plan(root: Path, args, paths, *, windows: bool, base="HEAD", level=None):
    level = level or args.level
    selection = _select(root, args, paths, level)
    gates = selection.gates
    verify = args.command == "verify" or level in ("milestone", "release")
    steps = []
    if "tools" in gates:
        steps.extend((
            Step("tooling.verification", (
                "python", "-B", "-m", "unittest", "discover", "-s", "tool", "-p", "test_*.py",
            )),
            Step("tooling.architecture", ("python", "-B", "tool/architecture_test.py")),
        ))
    elif "contracts" in gates:
        steps.append(Step("contracts.models", ("python", "-B", "tool/test_gen_http_models.py")))
    if verify and gates & {"tools", "contracts"}:
        steps.append(Step("contracts.audit", (
            "python", "-B", "tool/contracts.py", "verify", "--require-stamp",
        )))
    if "localization" in gates or "tools" in gates:
        steps.append(Step("l10n.test", (
            "python", "-B", "-m", "unittest", "discover", "-s", "tool/l10n", "-p", "test_import.py",
        )))
        steps.append(Step("l10n.check", (
            "python", "-B", "tool/l10n/import_catalog.py", "--local-only", "--check",
        )))
    if verify and (selection.flutter or gates & {"tools", "all_flutter"}):
        steps.append(Step("architecture", ("python", "-B", "tool/architecture.py", "--base", base)))
    _rust(steps, selection, verify)
    _flutter(root, steps, selection, verify)
    _platforms(steps, selection, windows, args.device)
    return Plan(level, selection, steps)
