"""CLI launcher and packaging stay headless and preserve argument boundaries."""
import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import terminal


class Launcher(unittest.TestCase):
    def test_release_cargo_preserves_flag_precedence_and_remaps_local_roots(self):
        home = Path.cwd() / "synthetic home"
        engine = home / "checkout" / "engine"
        env = {
            "CARGO_HOME": "registry cache",
            "CARGO_TARGET_DIR": "build files",
            "CARGO_BUILD_RUSTFLAGS": "-C overflow-checks=yes",
            "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS": "-C opt-level=z",
            "CARGO_TARGET_WASM32_UNKNOWN_UNKNOWN_RUSTFLAGS": "-C opt-level=s",
            "RUSTFLAGS": "-C debug-assertions=no",
            "CARGO_ENCODED_RUSTFLAGS": "-C\x1flink-arg=a b",
        }
        with (patch.object(terminal, "ENGINE", engine), patch.object(Path, "home", return_value=home),
              patch.object(terminal.subprocess, "check_output", return_value="host: x86_64-unknown-linux-gnu\n"),
              patch.object(terminal.subprocess, "Popen") as cargo,
              patch.object(terminal, "executable", return_value=Path("binary"))):
            cargo.return_value.__enter__.return_value.wait.return_value = 0
            for key, expected in (
                ("CARGO_ENCODED_RUSTFLAGS", "link-arg=a b"),
                ("RUSTFLAGS", "debug-assertions=no"),
                ("CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_RUSTFLAGS", "opt-level=z"),
                ("CARGO_BUILD_RUSTFLAGS", "overflow-checks=yes"),
            ):
                with self.subTest(key=key), patch.dict(terminal.os.environ, env, clear=True):
                    terminal.build(release=True)
                    flags = cargo.call_args.kwargs["env"]["CARGO_ENCODED_RUSTFLAGS"].split("\x1f")
                    self.assertEqual(flags[:2], ["-C", expected])
                    for root in (home, engine.parent, engine / "registry cache", engine / "build files"):
                        self.assertTrue(any(f.startswith(f"--remap-path-prefix={root}=") for f in flags))
                    self.assertEqual(dict(terminal.os.environ), env)
                del env[key]
            with patch.dict(terminal.os.environ, env, clear=True):
                terminal.build(release=False)
                self.assertIsNone(cargo.call_args.kwargs.get("env"))

    def test_default_release_uses_additive_cargo_config_and_the_selected_executable(self):
        with tempfile.TemporaryDirectory(prefix="release path ") as root:
            folder = Path(root)
            tool = folder / "nextreader-source"
            other = folder / "nextreader"
            tool.touch()
            other.touch()

            def artifact(name, path):
                return json.dumps({"reason": "compiler-artifact", "executable": str(path),
                                   "target": {"name": name, "kind": ["bin"]}})

            with (patch.dict(terminal.os.environ, {}, clear=True),
                  patch.object(Path, "home", return_value=folder),
                  patch.object(terminal.subprocess, "Popen") as cargo):
                proc = cargo.return_value.__enter__.return_value
                proc.stdout = [artifact(tool.name, tool), artifact(other.name, other)]
                proc.wait.return_value = 0
                self.assertEqual(terminal.build(release=True, source=True), tool)
                args = cargo.call_args.args[0]
                self.assertEqual(args[args.index("-p")+1], "nextreader_source_cli")
                self.assertEqual(args[args.index("--bin")+1], tool.name)
                config = args[args.index("--config")+1]
                self.assertTrue(config.startswith("build.rustflags="))
                flags = json.loads(config.removeprefix("build.rustflags="))
                self.assertIn(f"--remap-path-prefix={folder}=home", flags)
                self.assertIn(f"--remap-path-prefix={folder / '.cargo'}=cargo", flags)
                self.assertNotIn("CARGO_ENCODED_RUSTFLAGS", cargo.call_args.kwargs["env"])

    def test_only_our_binary_is_used_and_cli_arguments_never_reach_cargo(self):
        with patch.object(terminal, "build", return_value=Path("binary")) as build, \
                patch.object(terminal.subprocess, "call", return_value=4) as child:
            self.assertEqual(4, terminal.launch(["cli", "--json", "config", "get", "two words"]))
            build.assert_called_once_with(release=False)
            child.assert_called_once_with([Path("binary"), "--json", "config", "get", "two words"])

    def test_benchmarks_use_release_and_all_by_default(self):
        with patch.object(terminal, "build", return_value=Path("bin")) as build, \
                patch.object(terminal.subprocess, "call", return_value=0) as child:
            terminal.launch(["benchmark", "--json"])
            build.assert_called_once_with(release=True)
            child.assert_called_once_with([Path("bin"), "benchmark", "all", "--json"])
            terminal.launch(["benchmark", "baseline", "compare", "--file", "before.json"])
            self.assertEqual(child.call_args.args[0][1:], ["benchmark", "baseline", "compare", "--file", "before.json"])

    def test_missing_tool_is_a_redacted_versioned_error(self):
        out = io.StringIO()
        with patch.object(terminal, "build", side_effect=OSError("secret-marker")), \
                contextlib.redirect_stdout(out):
            self.assertEqual(7, terminal.launch(["cli", "--json", "doctor"]))
        self.assertNotIn("secret-marker", out.getvalue())
        reply = json.loads(out.getvalue())
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["error"]["code"], "unavailable")

    def test_missing_binary_is_never_replaced_by_a_path_search(self):
        with tempfile.TemporaryDirectory() as home:
            self.assertRaises(OSError, terminal.executable, [b"{}", b"non-json"])
            root = Path(home)
            fake = root / "nextreader"
            fake.touch()
            event = {"reason": "compiler-artifact", "target": {"name": "other", "kind": ["bin"]},
                     "executable": str(fake)}
            self.assertRaises(OSError, terminal.executable, [json.dumps(event)])
            event["target"]["name"] = "nextreader"
            self.assertEqual(terminal.executable([json.dumps(event)]), fake)
