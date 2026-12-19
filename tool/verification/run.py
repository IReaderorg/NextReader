"""Execute a plan sequentially, with one result per check and no raw SDK logs."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time


def invoke(step, root: Path) -> int:
    argv = list(step.argv)
    if argv[0] == "python":
        argv[0] = sys.executable
    elif argv[0] in ("flutter", "dart"):
        # Windows CreateProcess does not expand PATHEXT to find the SDK's
        # .bat launchers. Only the static arguments in plan.py reach them.
        executable = shutil.which(argv[0])
        if not executable:
            raise FileNotFoundError
        argv[0] = executable
    elif step.key == "android.unit":
        argv[0] = str(root / step.cwd / argv[0])
    if step.key == "web.lan":
        binary = "nextreader-server.exe" if os.name == "nt" else "nextreader-server"
        argv[-1] = str(Path(os.environ.get("CARGO_TARGET_DIR") or "target") / "debug" / binary)
    # Pass only reviewed command tokens. Test logs may include source text,
    # paths, API data or device identities, even on a successful run.
    return subprocess.run(
        argv, cwd=root / step.cwd, env=dict(os.environ, PUB_HOSTED_URL="https://pub.dev"),
        shell=False, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL, check=False,
    ).returncode


def execute(steps, root, *, cache=None, progress=None):
    """Run independent checks after a failure. Share exact checks across a comparison."""
    cache = {} if cache is None else cache
    results = []
    passed = set()
    for step in steps:
        result = {"id": step.key, "elapsedMs": 0}
        if step.unavailable:
            result.update(status="unavailable", hint=step.unavailable)
        elif not passed.issuperset(step.requires):
            result.update(status="blocked", hint="Fix the failed prerequisite and rerun.")
        elif step in cache:
            result.update(cache[step], reused=True, elapsedMs=0)
        else:
            if progress:
                progress(step.key)
            started = time.monotonic()
            try:
                code = invoke(step, root)
                result.update(status="passed" if code == 0 else "failed", exitCode=code)
                if code:
                    result["hint"] = "Run this check separately to inspect the local SDK output."
            except OSError:
                result.update(status="failed", hint="Check this tool's installation and working directory.")
            result["elapsedMs"] = round((time.monotonic() - started) * 1000)
            cache[step] = result.copy()
        if result["status"] == "passed":
            passed.add(step.key)
        results.append(result)
    return results
