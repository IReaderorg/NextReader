"""Offline release-envelope checks. No signing credentials or Xcode required."""

from pathlib import Path
import json
import plistlib
import tempfile
import tomllib
import unittest
from zipfile import ZipFile

import ios_package


class DeviceToolchainTests(unittest.TestCase):
    def test_hook_accepts_device_target(self):
        # native_toolchain_rust validates this before invoking cargo, even
        # if a workflow already installed the target with rustup.
        path = Path(__file__).resolve().parents[1] / 'engine/rust-toolchain.toml'
        with path.open('rb') as file:
            self.assertIn('aarch64-apple-ios', tomllib.load(file)['toolchain']['targets'])


class DevicePackageTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.app = self.root / 'Runner.app'
        self.app.mkdir()
        self.out = self.root / 'Omnira.ipa'
        self.settings = {
            'CFBundleIdentifier': 'dev.omnira.app',
            'CFBundleExecutable': 'Runner',
            'CFBundleSupportedPlatforms': ['iPhoneOS'],
            'CFBundleShortVersionString': '1.0.0',
            'CFBundleVersion': '2',
            'NSLocalNetworkUsageDescription': 'Transfer books between trusted devices.',
            'NSFaceIDUsageDescription': 'Unlock the library.',
        }
        self.write_plist()
        (self.app / 'Runner').write_bytes(b'runner')
        for name in ('App', 'Flutter', 'libomnira_engine'):
            framework = self.app / 'Frameworks' / (name + '.framework')
            framework.mkdir(parents=True)
            (framework / name).write_bytes(b'device')
        self.engine = framework / name
        self.manifest = self.app / 'Frameworks/App.framework/flutter_assets/NativeAssetsManifest.json'
        self.manifest.parent.mkdir()
        self.write_binding(name)

    def write_binding(self, name, target='ios_arm64'):
        uri = 'package:omnira/bridge/generated/frb_generated.io.dart'
        paths = {uri: ['absolute', f'@rpath/{name}.framework/{name}']}
        self.manifest.write_text(json.dumps({'native-assets': {target: paths}}), encoding='utf-8')

    def write_plist(self):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.settings))

    def package(self):
        ios_package.package(self.app, self.out, lambda path: 'arm64')

    def test_preserves_payload_only(self):
        (self.root / 'private').write_bytes(b'not a bundle file')
        self.package()
        with ZipFile(self.out) as zip_file:
            self.assertEqual(zip_file.read('Payload/Runner.app/Runner'), b'runner')
            self.assertIn('Payload/Runner.app/Frameworks/libomnira_engine.framework/libomnira_engine',
                          zip_file.namelist())
            self.assertTrue(all(n.startswith('Payload/Runner.app/') for n in zip_file.namelist()))
            self.assertTrue((zip_file.getinfo('Payload/Runner.app/Runner').external_attr >> 16) & 0o111)

    def test_rejects_unusable_binaries(self):
        with self.assertRaises(ValueError):
            ios_package.package(self.app, self.out, lambda path: 'x86_64')
        self.engine.unlink()
        with self.assertRaises(ValueError):
            self.package()
        self.assertFalse(self.out.exists())

    def test_requires_the_rust_binding_for_this_device_and_framework(self):
        self.manifest.unlink()
        with self.assertRaisesRegex(ValueError, 'binding'):
            self.package()
        for name, target in [('libomnira_engine', 'ios_x64'), ('other', 'ios_arm64')]:
            with self.subTest(name=name, target=target):
                self.write_binding(name, target)
                with self.assertRaisesRegex(ValueError, 'binding'):
                    self.package()
        self.assertFalse(self.out.exists())

    def test_accepts_flutter_framework_with_stripped_lib_prefix(self):
        self.engine.rename(self.engine.with_name('omnira_engine'))
        self.engine.parent.rename(self.engine.parent.with_name('omnira_engine.framework'))
        self.write_binding('omnira_engine')
        self.package()
        self.assertTrue(self.out.is_file())

    def test_rejects_wrong_device_plugin_without_overwriting_previous_package(self):
        self.package()
        previous = self.out.read_bytes()
        plugin = self.app / 'Frameworks/Player.framework'
        plugin.mkdir()
        (plugin / 'Player').write_bytes(b'simulator')
        with self.assertRaises(ValueError):
            ios_package.package(self.app, self.out,
                                lambda path: 'x86_64' if path.name == 'Player' else 'arm64')
        self.assertEqual(previous, self.out.read_bytes())

    def test_requires_local_network_and_face_id_purpose_strings(self):
        for key in ('NSLocalNetworkUsageDescription', 'NSFaceIDUsageDescription'):
            with self.subTest(key=key):
                original = self.settings.pop(key)
                self.write_plist()
                with self.assertRaisesRegex(ValueError, key):
                    self.package()
                self.settings[key] = original
        self.assertFalse(self.out.exists())

    def test_rejects_simulator_even_on_arm(self):
        self.settings['CFBundleSupportedPlatforms'] = ['iPhoneSimulator']
        self.write_plist()
        with self.assertRaises(ValueError):
            self.package()

    def test_no_signatures_profiles_or_development_content(self):
        for item in ('embedded.mobileprovision', '_CodeSignature', '.env', 'fixture.wasm',
                     'Runner.debug.dylib', '__preview.dylib', 'Runner.app.dSYM', 'private.key',
                     'identity.pfx', 'development.keychain-db',
                     'omnira-source', 'credentials.p12', 'library.sqlite3', 'library.sqlite',
                     'library.db', 'library.sqlite3-wal', 'library.db-journal', 'tracking.sqlite-shm'):
            with self.subTest(item=item):
                path = self.app / item
                path.touch()
                with self.assertRaises(ValueError):
                    self.package()
                path.unlink()


if __name__ == '__main__':
    unittest.main()
