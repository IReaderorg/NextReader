"""Synthetic files and in-memory protocol replies. No process or device discovery."""
from contextlib import redirect_stdout, redirect_stderr
import io
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch, Mock

from owned_files import directory, lease
from web_build import Artifacts
import workspaces
import warm
import warm_inputs
import warm_probes


class Warm(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.state = self.root / ".local/workspaces"
        self.worker = self.state / "reader"
        self.cli = self.enterContext(patch("warm_probes.subprocess.run"))
        self.enterContext(patch("subprocess.Popen", side_effect=AssertionError("unexpected child")))
        self.http = self.enterContext(patch("warm_probes.http.client.HTTPConnection"))
        self.adb = self.enterContext(patch("warm_probes.socket.create_connection"))
        self.enterContext(patch.object(workspaces, "ROOT", self.root))
        self.enterContext(patch.dict(os.environ, {"NEXTREADER_DEV_HOME": str(self.worker / "home")},
                                     clear=True))
        self.item = dict(feature="reader", scopes=["app/lib/features/reader"], updated=int(time.time()),
                         browser=True, device=True, port=27125, isolatedBuild=False, runtime=None)

    def write(self, name, data):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(data, encoding="utf-8")
        return file

    def setup_workspace(self):
        directory(self.root, ".local", "workspaces")
        workspaces._runtime(self.state, "reader", self.item, create=True)
        self.update_registry()

    def update_registry(self):
        workspaces._write(self.state, {"reader": self.item})

    def setup_build(self):
        self.setup_workspace()
        for file in ("pubspec.yaml", "pubspec.lock", "lib/main.dart"):
            self.write("app/" + file, "fixture")
        self.write("app/.dart_tool/package_config.json", json.dumps({
            "flutterVersion": "3.50.3", "generatorVersion": "3.14.3", "packages": []}))
        Artifacts(self.root).ensure(lambda: (
            self.write("app/build/web/index.html", "reader"), self.write("app/build/web/main.dart.js", "js")))
        for folder in ("", "server/", "cli/", "source_sdk/", "source_host/"):
            self.write("engine/" + folder + "Cargo.toml", "fixture")
            self.write("engine/" + folder + "src/lib.rs", "fixture")
        self.write("engine/Cargo.lock", "lock")
        self.artifact = self.write("engine/target/debug/" + warm_inputs.CLI_NAME, "compiled")
        warm_inputs.remember(self.root, self.artifact, warm_inputs.inputs(self.root))

    def reply(self, **result):
        self.cli.return_value = Mock(returncode=0, stdout=json.dumps(
            dict(version=1, ok=True, result=result)).encode())

    def call(self, *args, expected=0):
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = warm.main([*args, "--json"], root=self.root)
        self.assertEqual(expected, code, out.getvalue())
        self.assertEqual("", err.getvalue())
        for secret in ("sensitive-user", "secret-marker", "27125", str(self.root), "serialabc",
                       "reader", self.item["runtime"]):
            if secret:
                self.assertNotIn(secret, out.getvalue())
        return json.loads(out.getvalue())

    def probe(self, resource, *flags, expected=0):
        result = self.call("check", "--resource", resource, "--probe", "--name", "reader", *flags,
                           expected=expected)
        return result["resources"][resource]

    def test_passive_status_creates_nothing_and_makes_no_connection(self):
        self.assertFalse(self.call("status")["ready"])
        self.assertFalse((self.root / ".local").exists())
        self.setup_build()
        self.assertTrue(self.call("check")["ready"])
        result = self.call("status", "--name", "reader", "--resource", "server", "--resource", "browser")
        self.assertFalse(result["ready"])
        self.cli.assert_not_called()
        self.adb.assert_not_called()
        self.http.assert_not_called()

    def test_locked_or_modified_outputs_block_web_and_server(self):
        self.setup_build()
        with lease(self.root / ".local/build/web.lock"):
            self.assertEqual("busy", self.probe("server", expected=1)["reason"])
        self.write("app/build/web/main.dart.js", "changed")
        self.assertFalse(self.call("check", expected=1)["ready"])
        self.probe("server", expected=1)
        self.cli.assert_not_called()

    def test_server_uses_exact_lease_port_build_and_cli_with_private_home(self):
        self.setup_build()
        self.reply(mode="server", targetSchema=22, database=dict(status="counted", schemaVersion=22))
        info = warm.serve_info(self.root, "reader")
        self.assertEqual(self.item["port"], info["port"])
        with patch.dict(os.environ, {"TOKEN": "secret-marker"}):
            self.assertTrue(self.probe("server")["ready"])
        args = self.cli.call_args.args[0]
        self.assertEqual(self.artifact, Path(args[0]))
        self.assertIn("doctor", args)
        self.assertEqual(str(self.worker / "server"), args[args.index("--data-dir") + 1])
        env = self.cli.call_args.kwargs["env"]
        self.assertNotIn("TOKEN", env)
        self.assertEqual(str(self.worker / "home"), env["NEXTREADER_DEV_HOME"])
        self.assertEqual(f"27125:{info['key']}", env["NEXTREADER_EXPECT_WORKSPACE"])
        self.reply(mode="local", database=dict(status="counted"))
        self.probe("server", expected=1)
        self.cli.reset_mock()
        self.write("engine/server/src/lib.rs", "changed")
        self.assertNotEqual(info["key"], warm.serve_info(self.root, "reader")["key"])
        self.probe("server", expected=1)
        self.cli.assert_not_called()

    def test_completed_web_rebuild_reuses_unchanged_server_and_cli(self):
        self.setup_build()
        self.reply(mode="server", targetSchema=22, database=dict(status="counted", schemaVersion=22))
        before = warm.serve_info(self.root, "reader")
        self.write("app/lib/main.dart", "changed view")
        self.probe("server", expected=1)
        self.cli.assert_not_called()
        Artifacts(self.root).ensure(lambda: self.write("app/build/web/main.dart.js", "updated view"))
        self.assertEqual(before, warm.serve_info(self.root, "reader"))
        self.probe("server")
        self.write("engine/cli/src/lib.rs", "cli only")
        self.assertEqual(before, warm.serve_info(self.root, "reader"))
        self.assertIsNone(warm_inputs.verified(self.root, warm_inputs.inputs(self.root)))

    def test_profile_and_simulator_are_scoped_and_checked(self):
        self.setup_build()
        self.reply(profile="reader", fixtureVersion=1, fixture=dict(preset="small"),
                   database=dict(status="healthy"))
        self.probe("profile", "--fixture", "small")
        self.assertEqual(["dev", "profile", "inspect", "reader"], self.cli.call_args.args[0][-4:])
        self.probe("profile", "--fixture", "offline", expected=1)
        self.reply(profile="reader", fixtureVersion=1, fixture=dict(preset="small"),
                   database=dict(status="damaged"))
        self.probe("profile", "--fixture", "small", expected=1)
        self.reply(apiVersion=1, host="127.0.0.1", port=31245, preset="offline", running=True)
        self.probe("services", "--preset", "offline")
        self.assertEqual(["--profile", "reader", "dev", "services", "status"],
                         self.cli.call_args.args[0][-5:])
        self.probe("services", "--preset", "success", expected=1)
        self.reply(apiVersion=1, host="sensitive-user", port=31245, preset="offline", running=True)
        self.probe("services", "--preset", "offline", expected=1)
        self.cli.return_value.stdout = b"secret-marker"
        self.probe("profile", "--fixture", "small", expected=1)

    def test_ambiguous_cli_receipt_is_not_authority_to_run_an_executable(self):
        self.setup_build()
        receipt = self.root / ".local/build/cli-warm.json"
        original = receipt.read_text(encoding="utf-8")
        for prefix in ('"owner":"foreign",', '"unexpected":true,'):
            receipt.write_text("{" + prefix + original.strip()[1:], encoding="utf-8")
            self.probe("server", expected=1)
            self.cli.assert_not_called()

    def test_ownership_expiry_and_artifact_substitution_precede_execution(self):
        self.setup_build()
        self.artifact.write_text("changed")
        self.probe("profile", "--fixture", "small", expected=1)
        self.artifact.write_text("compiled")
        self.item["updated"] -= workspaces.STALE_SECONDS + 1
        self.update_registry()
        self.probe("services", "--preset", "success", expected=1)
        self.item["updated"] = int(time.time())
        self.update_registry()
        self.write(self.worker / ".workspace.json", '{"owner":"secret-marker"}')
        self.probe("server", expected=1)
        self.cli.assert_not_called()

    def test_specific_device_requires_reserved_lane_and_matching_kind(self):
        self.setup_workspace()
        with patch("warm_probes.properties", return_value=("1", "0", "samsung")) as properties:
            self.item["device"] = False
            self.update_registry()
            self.probe("android", "--device", "serialabc", expected=1)
            properties.assert_not_called()
            self.item["device"] = True
            self.update_registry()
            from verification.resources import reserve
            with reserve(self.root, ("device",)):
                self.probe("android", "--device", "serialabc", expected=1)
            properties.assert_not_called()
            state = self.probe("android", "--device", "serialabc")
            self.assertEqual("physical", state["kind"])
            self.assertTrue(state["samsung"])
            properties.return_value = ("1", "1", "unknown")
            self.probe("android", "--device", "serialabc", expected=1)
            self.probe("android", "--device", "serialabc", "--emulator")
            properties.return_value = ("", "0", "samsung")
            self.probe("android", "--device", "serialabc", expected=1)

    def test_browser_only_uses_dedicated_profile_and_identity(self):
        self.setup_workspace()
        path = "/devtools/browser/01234567-89ab-cdef-0123-456789abcdef"
        marker = self.write(self.worker / "browser/DevToolsActivePort", f"9222\n{path}")
        response = self.http.return_value.getresponse.return_value
        response.status = 200
        response.read.return_value = json.dumps({
            "webSocketDebuggerUrl": f"ws://127.0.0.1:9222{path}", "Browser": "Chrome/134.0"}).encode()
        self.probe("browser")
        self.assertEqual(("127.0.0.1", 9222), self.http.call_args.args)
        self.assertEqual(("GET", "/json/version"), self.http.return_value.request.call_args.args)
        response.status = 302
        self.probe("browser", expected=1)
        response.status = 200
        response.read.return_value = b'{"webSocketDebuggerUrl": "ws://sensitive-user/secret-marker"}'
        self.probe("browser", expected=1)
        self.http.reset_mock()
        marker.write_text("80\n" + path)
        self.probe("browser", expected=1)
        self.http.assert_not_called()

    def test_gradle_wrapper_cache_and_project_state_are_independent_of_daemon(self):
        props = self.write("app/android/gradle/wrapper/gradle-wrapper.properties",
                           "distributionUrl=https\\://services.gradle.org/distributions/gradle-8.14-bin.zip\n")
        self.call("check", "--resource", "gradle", expected=1)
        for file in ("fileHashes/fileHashes.bin", "executionHistory/executionHistory.bin"):
            self.write("app/android/.gradle/8.14/" + file, "cache")
        row = self.call("check", "--resource", "gradle")["resources"]["gradle"]
        self.assertEqual("unknown", row["daemon"])
        props.write_text("distributionUrl=https\\://services.gradle.org/distributions/gradle-9.0-bin.zip")
        self.call("check", "--resource", "gradle", expected=1)
        self.cli.assert_not_called()

    def test_unsupported_parameters_never_echo_private_input(self):
        self.call("check", "--device", "serialabc", expected=2)
        self.call("check", "--name", "../sensitive-user", "--resource", "server", expected=2)
        self.call("status", "--url", "secret-marker", expected=2)
        self.call("status", "--resource", "profile", "--probe", expected=2)
        self.cli.assert_not_called()

    def test_existing_adb_transport_only_and_no_shell_interpolation(self):
        self.setup_workspace()
        def fake_peer(payload):
            peer = Mock()
            peer.recv.side_effect = io.BytesIO(payload).read
            peer.__enter__ = Mock(return_value=peer)
            peer.__exit__ = Mock(return_value=False)
            return peer

        protocol = fake_peer(b"OKAY00040029")
        phone = fake_peer(b"OKAYOKAY1\r\n\r\nsamsung\r\n")
        self.adb.side_effect = [protocol, phone]
        result = self.probe("android", "--device", "serialabc")
        self.assertEqual("physical", result["kind"])
        self.assertTrue(result["samsung"])
        self.assertEqual(2, self.adb.call_count)
        for request in self.adb.call_args_list:
            self.assertEqual(("127.0.0.1", 5037), request.args[0])
        first, second = [args.args[0][4:] for args in phone.sendall.call_args_list]
        self.assertEqual(b"host:transport:serialabc", first)
        self.assertEqual(b"shell:getprop sys.boot_completed; getprop ro.kernel.qemu; "
                         b"getprop ro.product.manufacturer", second)
        self.adb.reset_mock()
        self.adb.side_effect = [fake_peer(b"FAIL")]
        self.probe("android", "--device", "serialabc", expected=1)
        self.assertEqual(1, self.adb.call_count)
        self.call("check", "--name", "reader", "--probe", "--resource", "android",
                  "--device", "serialabc:5555", expected=2)

    def test_stale_service_and_shared_lanes_are_ineligible(self):
        self.setup_build()
        self.reply(apiVersion=1, host="127.0.0.1", port=31245, preset="retryable", running=True)
        self.probe("services", "--preset", "retryable", expected=1)
        self.cli.assert_not_called()
        with lease(self.state / "registry.lock"):
            self.assertEqual("busy", self.probe("profile", "--fixture", "small", expected=1)["reason"])
        self.cli.assert_not_called()

    def test_matching_cargo_artifact_is_recorded_only_for_workspace_build(self):
        import terminal
        self.setup_build()
        self.artifact.write_text("recompiled")
        cargo = Mock()
        cargo.stdout = [json.dumps({"reason": "compiler-artifact", "executable": str(self.artifact),
                                   "target": {"name": "nextreader", "kind": ["bin"]}})]
        cargo.wait.return_value = 0
        with patch.object(terminal, "ENGINE", self.root / "engine"), patch("subprocess.Popen") as popen:
            popen.return_value.__enter__.return_value = cargo
            with patch.dict(os.environ, {"NEXTREADER_DEV_HOME": str(self.root / "other")}):
                terminal.build(release=False)
                self.assertIsNone(warm_inputs.verified(self.root, warm_inputs.inputs(self.root)))
            terminal.build(release=False)
            self.assertEqual(self.artifact, warm_inputs.verified(self.root, warm_inputs.inputs(self.root)))
        self.write("engine/src/lib.rs", "unexpected change")
        self.assertIsNone(warm_inputs.verified(self.root, warm_inputs.inputs(self.root)))

    def test_old_browser_marker_and_foreign_artifacts_are_rejected_before_probes(self):
        self.setup_build()
        marker = self.write(self.worker / "browser/DevToolsActivePort",
                            "9222\n/devtools/browser/01234567-89ab-cdef-0123-456789abcdef")
        os.utime(marker, (1, 1))
        self.probe("browser", expected=1)
        self.http.assert_not_called()
        location = self.root / ".local/build/cli-warm.json"
        record = json.loads(location.read_text())
        record["artifact"] = "../sensitive-user"
        location.write_text(json.dumps(record))
        self.probe("server", expected=1)
        self.cli.assert_not_called()

    def test_isolated_target_never_executes_a_different_workers_binary(self):
        self.item["isolatedBuild"] = True
        self.setup_build()
        self.probe("profile", "--fixture", "small", expected=1)
        self.cli.assert_not_called()
        binary = self.write(self.worker / "cargo/debug" / warm_inputs.CLI_NAME, "isolated")
        warm_inputs.remember(self.root, binary, warm_inputs.inputs(self.root))
        self.reply(profile="reader", fixtureVersion=1, fixture=dict(preset="small"),
                   database=dict(status="healthy"))
        self.probe("profile", "--fixture", "small")
        self.assertEqual(binary, self.cli.call_args.args[0][0])

    def test_oversize_or_replaced_receipt_cannot_trigger_a_probe(self):
        self.setup_build()
        receipt = self.root / ".local/build/cli-warm.json"
        receipt.write_bytes(b"X" * 1025)
        self.probe("profile", "--fixture", "small", expected=1)
        self.cli.assert_not_called()
        with self.assertRaises(ValueError):
            warm_inputs.remember(self.root, self.artifact, warm_inputs.inputs(self.root))
        self.assertEqual(b"X" * 1025, receipt.read_bytes())

    def test_entry_point_status_never_discovers_sdks(self):
        import dev
        with patch("dev.configure_sdk", side_effect=AssertionError("unexpected SDK lookup")), \
                patch("warm.main", return_value=0) as entry:
            self.assertEqual(0, dev.main(["warm", "status", "--json"]))
            entry.assert_called_once_with(["status", "--json"])
