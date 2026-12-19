"""Example automation. Run with an explicit, trusted nextreader binary."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def verify(executable: Path):
    with tempfile.TemporaryDirectory(prefix="nextreader-smoke-") as folder:
        root = Path(folder).resolve()
        env = dict(os.environ, NEXTREADER_DATA_DIR=str(root / "ordinary"),
                   NEXTREADER_DEV_HOME=str(root / "profiles"))

        def call(*args):
            result = subprocess.run([executable, "--json", "--quiet", *args],
                                    shell=False, env=env, cwd=root, capture_output=True, timeout=60)
            reply = json.loads(result.stdout)
            if reply.get("version") != 1:
                raise RuntimeError("Unknown reply version")
            if result.returncode or reply["ok"] is not True:
                raise RuntimeError(reply["error"]["code"])
            return reply["result"]

        call("dev", "profile", "create", "automation", "--books", "100", "--chapters", "1000")
        health = call("--profile", "automation", "database", "verify")
        if health["status"] != "healthy" or health["counts"]["books"] != 100:
            raise RuntimeError("Unexpected synthetic library")
        checks = call("dev", "contracts", "verify")["checks"]
        passed = call("dev", "scenario", "run", "--all")["passed"]
        if not checks or not passed or (root / "ordinary").exists():
            raise RuntimeError("Incomplete or unisolated checks")
        return {"version": 1, "books": 100, "checks": checks, "scenarios": passed}


if __name__ == "__main__":
    print(json.dumps(verify(Path(sys.argv[1]).resolve(strict=True))))
