"""Reuse a local Flutter web build only while its inputs and output agree."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

import web_gzip
from owned_files import Busy, UnsafePath, atomic_record, directory, lease, plain

ROOT = Path(__file__).resolve().parents[1]
BUILD = ["flutter", "build", "web", "--no-pub"]
OWNER = "nextreader.web.v1"


class BuildError(RuntimeError):
    pass


def fingerprint(root, paths, *, digests=None):
    digest = hashlib.sha256()
    for path in sorted(paths):
        relative = path.relative_to(root).as_posix()
        digest.update(relative.encode() + b"\0")
        # Generated bridge files are owned by FRB. Observe replacement metadata
        # without opening their generated source.
        if path.name.startswith("frb_generated"):
            meta = path.stat()
            digest.update(str((meta.st_size, meta.st_mtime_ns, meta.st_ctime_ns)).encode())
        else:
            with path.open("rb") as stream:
                member = hashlib.file_digest(stream, "sha256").digest()
            digest.update(member)
            if digests is not None:
                digests[relative] = member
    return digest.hexdigest()


def files(folder):
    if plain(folder, directory=True):
        for item in folder.iterdir():
            if item.is_dir():
                yield from files(item)
            elif plain(item):
                yield item


class Artifacts:
    def __init__(self, root=ROOT, *, community_defaults=False):
        self.root = root
        self.include_community = community_defaults
        self.app = root / "app"
        self.output = self.app / "build/web"
        self.stamp = root / ".local/build/web.json"

    def lease(self):
        return lease(directory(self.root, ".local", "build") / "web.lock")

    def community_defaults(self):
        return self.root / ".local/ireader-community.json"

    def inputs(self):
        config = self.app / ".dart_tool/package_config.json"
        if not plain(config):
            raise BuildError("Run flutter pub get --enforce-lockfile first.")
        deps = json.loads(config.read_bytes())
        if not (deps.get("flutterVersion") and deps.get("generatorVersion")):
            raise BuildError("Flutter and Dart versions are required for reuse.")
        # Pub's lock and resolved config pin SDK and hosted packages. Include
        # local dependency sources. Refuse external path overrides for reuse.
        allowed = [deps.get(key, "").rstrip("/") + "/" for key in ("flutterRoot", "pubCache")]
        for package in deps["packages"]:
            uri = package["rootUri"]
            if uri == "../" or any(uri.startswith(p) for p in allowed if p.startswith("file:")):
                continue
            if (uri.startswith("../packages/") and "\\" not in uri and "%" not in uri
                    and ".." not in uri.split("/")[1:]):
                continue
            raise BuildError("Untracked package directory. Refresh the locked dependencies.")
        watched = [config, self.app / "pubspec.yaml", self.app / "pubspec.lock"]
        for name in ("lib", "web", "hook", "assets", "packages"):
            watched.extend(files(self.app / name))
        overrides = self.app / "pubspec_overrides.yaml"
        if overrides.exists():
            watched.append(overrides)
        flags = [os.getenv(key) for key in ("FLUTTER_WEB_CANVASKIT_URL", "DART_DEFINES")]
        if self.include_community:
            defaults = self.community_defaults()
            if not plain(defaults.parent, directory=True) or not plain(defaults):
                raise BuildError("Explicit community defaults require a local configuration file.")
            flags.append(hashlib.sha256(defaults.read_bytes()).hexdigest())
        signature = [OWNER, BUILD, flags, fingerprint(self.app, watched)]
        return hashlib.sha256(json.dumps(signature).encode()).hexdigest()

    def outputs(self, digests=None):
        for name in ("index.html", "main.dart.js"):
            if not plain(self.output / name):
                return None
        return fingerprint(self.output, files(self.output), digests=digests)

    def record(self):
        try:
            for path in (self.stamp.parent.parent, self.stamp.parent):
                if not plain(path, directory=True):
                    return None
            if not plain(self.stamp):
                return None
            if self.stamp.stat().st_size <= 2048:
                data = json.loads(self.stamp.read_bytes())
                if isinstance(data, dict) and data.get("owner") == OWNER:
                    return data
        except (UnsafePath, ValueError):
            pass
        raise BuildError("Unrecognized web metadata. Inspect the local build directory.")

    def _reusable(self, record, digests=None):
        return bool(record and record.get("inputs") == self.inputs() and record.get("outputs")
                    and record["outputs"] == self.outputs(digests))

    def status(self):
        record = self.record()
        return {
            "version": 1,
            "cache": "web",
            "tracked": bool(record),
            "reusable": self._reusable(record),
        }

    def invalidate(self):
        with self.lease():
            if self.record():
                self.stamp.unlink()

    def ensure(self, compile_web):
        with self.lease():
            digests = {}
            if self._reusable(self.record(), digests):
                web_gzip.prepare(self.root, digests)
                return "reused"
            before = self.inputs()
            if self.record():
                self.stamp.unlink()
            compile_web()
            digests.clear()
            after = self.outputs(digests)
            if not after or before != self.inputs():
                raise BuildError("Web inputs changed or the build was incomplete. Rebuild before serving.")
            atomic_record(self.stamp, {"owner": OWNER, "inputs": before, "outputs": after})
            web_gzip.prepare(self.root, digests)
            return "built"


def main(args):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["status", "invalidate", "ensure", "check"])
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--community-defaults", action="store_true")
    options = parser.parse_args(args)
    start = time.monotonic()
    cache = Artifacts(community_defaults=options.community_defaults)
    try:
        if options.action == "ensure":
            def compile_web():
                build_args = BUILD[1:]
                if cache.include_community:
                    build_args.append("--dart-define-from-file=../.local/ireader-community.json")
                subprocess.run([shutil.which("flutter") or "flutter", *build_args], cwd=cache.app, check=True,
                               stdout=sys.stderr if options.json else None)
            state = {"version": 1, "cache": "web", "action": cache.ensure(compile_web)}
        else:
            if options.action == "invalidate":
                cache.invalidate()
            state = cache.status()
            if options.action == "check" and not state["reusable"]:
                raise BuildError("Refresh the web build by running serve without -SkipWebBuild.")
        state["elapsedMs"] = round((time.monotonic() - start) * 1000)
        if options.json:
            print(json.dumps(state))
        else:
            action = state.get("action") or ("current" if state["reusable"] else "stale")
            print("Web build", action, f'({state["elapsedMs"]} ms)')
        return 0
    except (BuildError, Busy, OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as err:
        message = str(err) if isinstance(err, (BuildError, Busy)) else "Check Flutter and the local web build."
        if options.json:
            print(json.dumps({"version": 1, "error": "web_build", "message": message}))
        else:
            print(message, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
