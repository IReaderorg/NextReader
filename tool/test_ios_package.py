"""Offline release-envelope checks. No signing credentials or Xcode required."""

from pathlib import Path
import json
import plistlib
import tempfile
import tomllib
import unittest
from unittest.mock import patch
from zipfile import ZipFile

import ios_package


class DeviceToolchainTests(unittest.TestCase):
    def test_hook_accepts_device_target(self):
        # native_toolchain_rust validates this before invoking cargo, even
        # if a workflow already installed the target with rustup.
        path = Path(__file__).resolve().parents[1] / 'engine/rust-toolchain.toml'
        with path.open('rb') as file:
            self.assertIn('aarch64-apple-ios', tomllib.load(file)['toolchain']['targets'])


class DeviceBuildTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.project = Path(folder.name)
        self.objc = self.project / 'ios/Runner/GeneratedPluginRegistrant.m'
        self.swift = self.project / 'ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift'
        self.objc.parent.mkdir(parents=True)
        self.swift.parent.mkdir(parents=True)
        self.objc.write_text('''#if __has_include(<integration_test/IntegrationTestPlugin.h>)
#import <integration_test/IntegrationTestPlugin.h>
#else
@import integration_test;
#endif
  [IntegrationTestPlugin registerWithRegistrar:[registry registrarForPlugin:@"IntegrationTestPlugin"]];
''' + ''.join(f'  [{name} registerWithRegistrar:[registry registrarForPlugin:@"{name}"]];\n'
              for name in ('FilePickerPlugin', 'FlutterSecureStorageDarwinPlugin',
                           'InAppWebViewFlutterPlugin', 'LocalAuthPlugin',
                           'SharedPreferencesPlugin', 'URLLauncherPlugin')), encoding='utf-8')
        self.swift.write_text('''        .package(name: "integration_test", path: "../integration_test"),
        .package(name: "file_picker_darwin", path: "../file_picker_darwin")
                .product(name: "integration-test", package: "integration_test"),
                .product(name: "file-picker-darwin", package: "file_picker_darwin")
''', encoding='utf-8')

    def test_unsigned_build_excludes_test_plugin_and_restores_inputs_on_error(self):
        original = [self.objc.read_bytes(), self.swift.read_bytes()]

        def build(command, *, cwd, check):
            self.assertEqual(cwd, self.project)
            self.assertTrue(check)
            self.assertEqual(command, ['flutter', 'build', 'ios', '--no-pub', '--release',
                                       '--no-codesign', '--dart-define=APP_VERSION=1.0.0'])
            self.assertNotIn(b'IntegrationTestPlugin', self.objc.read_bytes())
            self.assertNotIn(b'integration_test', self.objc.read_bytes())
            self.assertNotIn(b'integration_test', self.swift.read_bytes())
            self.assertIn(b'file_picker_darwin', self.swift.read_bytes())
            self.assertIn(b'FilePickerPlugin', self.objc.read_bytes())
            raise RuntimeError('interrupted')

        with patch('subprocess.run', side_effect=build), self.assertRaisesRegex(RuntimeError, 'interrupted'):
            ios_package.build_device(self.project, '1.0.0')
        self.assertEqual(original, [self.objc.read_bytes(), self.swift.read_bytes()])

    def test_refuses_missing_registration_or_unrecognized_test_dependency(self):
        for path, extra in [(self.swift, 'import integration_test\n'),
                            (self.objc, '  [IntegrationTestPlugin unexpected];\n')]:
            original = path.read_bytes()
            with self.subTest(path=path.name), patch('subprocess.run') as run:
                path.write_bytes(original + extra.encode())
                with self.assertRaises(ValueError):
                    ios_package.build_device(self.project, '1.0.0')
                run.assert_not_called()
            path.write_bytes(original)
        self.objc.write_bytes(self.objc.read_bytes().replace(b'FilePickerPlugin', b'MissingPlugin'))
        with patch('subprocess.run') as run, self.assertRaisesRegex(ValueError, 'FilePickerPlugin'):
            ios_package.build_device(self.project, '1.0.0')
        run.assert_not_called()

    def test_rejects_regenerated_inputs_and_restores_development_registration(self):
        original = self.objc.read_bytes()
        with patch('subprocess.run', side_effect=lambda *a, **k: self.objc.write_bytes(original)):
            with self.assertRaisesRegex(ValueError, 'changed'):
                ios_package.build_device(self.project, '1.0.0')
        self.assertEqual(self.objc.read_bytes(), original)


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
            'MinimumOSVersion': '15.0',
            'NSLocalNetworkUsageDescription': 'Transfer books between trusted devices.',
            'NSFaceIDUsageDescription': 'Unlock the library.',
        }
        self.write_plist()
        (self.app / 'Runner').write_bytes(b'runner')
        for name in ('App', 'Flutter', 'libomnira_engine'):
            self.engine = self.add_framework(name)
        self.manifest = self.app / 'Frameworks/App.framework/flutter_assets/NativeAssetsManifest.json'
        self.manifest.parent.mkdir()
        self.write_binding(name)

    def add_framework(self, name, version='15.0'):
        framework = self.app / 'Frameworks' / (name + '.framework')
        framework.mkdir(parents=True)
        binary = framework / name
        binary.write_bytes(b'device')
        info = {'CFBundleExecutable': name, 'CFBundlePackageType': 'FMWK',
                'MinimumOSVersion': version}
        if name == 'Flutter':
            info['BuildMode'] = 'release'
        (framework / 'Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
        return binary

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
        self.engine.unlink()
        (self.engine.parent / 'Info.plist').unlink()
        self.engine.parent.rmdir()
        self.add_framework('omnira_engine')
        self.write_binding('omnira_engine')
        self.package()
        self.assertTrue(self.out.is_file())

    def test_rejects_wrong_device_plugin_without_overwriting_previous_package(self):
        self.package()
        previous = self.out.read_bytes()
        self.add_framework('Player', '14.0')
        with self.assertRaises(ValueError):
            ios_package.package(self.app, self.out,
                                lambda path: 'x86_64' if path.name == 'Player' else 'arm64')
        self.assertEqual(previous, self.out.read_bytes())

    def test_requires_ios_15_and_compatible_frameworks(self):
        for version in ('14.0', '15.1', '15.invalid', 15):
            with self.subTest(version=version), self.assertRaises(ValueError):
                self.settings['MinimumOSVersion'] = version
                self.write_plist()
                self.package()
        self.settings['MinimumOSVersion'] = '15.0.0'
        self.write_plist()
        self.add_framework('Compatible', '14.7')
        self.package()
        self.add_framework('Incompatible', '15.0.1')
        with self.assertRaises(ValueError):
            self.package()

    def test_requires_matching_framework_metadata_and_release_flutter(self):
        info = self.app / 'Frameworks/Flutter.framework/Info.plist'
        original = plistlib.loads(info.read_bytes())
        for change in ({'CFBundleExecutable': 'Other'}, {'CFBundlePackageType': 'APPL'},
                       {'BuildMode': 'profile'}, {'MinimumOSVersion': ''}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                info.write_bytes(plistlib.dumps(original | change))
                self.package()
        info.write_bytes(plistlib.dumps(original))
        (self.engine.parent / 'Info.plist').unlink()
        with self.assertRaises(ValueError):
            self.package()

    def test_checks_device_load_commands_even_for_arm64(self):
        for platform, minimum in [('IOS', '15.0'), ('IOSSIMULATOR', '15.0'),
                                  ('IOS', '16.0'), ('IOS', '')]:
            build = f'      cmd LC_BUILD_VERSION\n platform {platform}\n    minos {minimum}\n      sdk 26.0\n'
            with self.subTest(build=build), patch('subprocess.check_output',
                                                   side_effect=[build, 'arm64\n']):
                if platform == 'IOS' and minimum == '15.0':
                    self.assertEqual(ios_package.device_architectures(self.app / 'Runner'), 'arm64')
                else:
                    with self.assertRaises(ValueError):
                        ios_package.device_architectures(self.engine)

    def test_signed_or_unknown_runner_is_rejected_before_shim_staging(self):
        (self.app / 'Frameworks/libswiftCompatibilitySpan.dylib').write_bytes(b'universal')
        for code, message in [(0, ''), (1, 'cannot determine signature')]:
            with self.subTest(code=code), patch('sys.argv', ['ios_package', str(self.app), str(self.out)]), \
                    patch('sys.stderr'), patch('subprocess.run') as run, patch('subprocess.check_output') as inspect:
                run.return_value.returncode = code
                run.return_value.stderr = message
                with self.assertRaises(SystemExit):
                    ios_package.main()
                run.assert_called_once_with(['codesign', '-d', str(self.app)], capture_output=True, text=True)
                inspect.assert_not_called()
                self.assertFalse(self.out.exists())

    def test_span_legacy_iphoneos_command_is_checked_not_assumed(self):
        shim = self.app / 'Frameworks/libswiftCompatibilitySpan.dylib'
        legacy = '      cmd LC_VERSION_MIN_IPHONEOS\n  cmdsize 16\n  version 12.2\n      sdk 26.0\n'
        modern = '      cmd LC_BUILD_VERSION\n platform IOS\n    minos 12.2\n'
        with patch('subprocess.check_output', side_effect=[legacy, 'arm64\n']):
            self.assertEqual(ios_package.device_architectures(shim), 'arm64')
        for build in (legacy.replace('12.2', '15.1'), legacy.replace('12.2', 'bad'),
                      legacy.replace('IPHONEOS', 'MACOSX'), legacy + legacy,
                      legacy + modern, modern + modern, ' platform IOS\n minos 12.2\n',
                      '  version 12.2\n', ''):
            with self.subTest(build=build), patch('subprocess.check_output', return_value=build):
                with self.assertRaises(ValueError):
                    ios_package.device_architectures(shim)
        with patch('subprocess.check_output', return_value=legacy), self.assertRaises(ValueError):
            ios_package.device_architectures(self.app / 'Runner')
        engine_legacy = '      cmd LC_VERSION_MIN_IPHONEOS\n  cmdsize 16\n  version 10.0\n      sdk 26.0\n'
        expected = '@rpath/libomnira_engine.framework/libomnira_engine'
        with patch('subprocess.check_output', side_effect=[
            engine_legacy, 'arm64\n', f'libomnira_engine:\n{expected}\n'
        ]):
            self.assertEqual(ios_package.device_architectures(self.engine), 'arm64')
        with patch('subprocess.check_output', return_value=engine_legacy.replace('10.0', '15.1')), \
                self.assertRaises(ValueError):
            ios_package.device_architectures(self.engine)

    def test_span_universal_input_only_packages_a_rechecked_arm64_device_slice(self):
        shim = self.app / 'Frameworks/libswiftCompatibilitySpan.dylib'
        shim.write_bytes(b'universal')
        ios = '      cmd LC_BUILD_VERSION\n platform IOS\n    minos 12.2\n      sdk 26.0\n'
        slices = {'arm64': ios, 'arm64e': ios}
        staged = {'archs': 'arm64', 'build': ios}

        def inspect(command, *, text):
            self.assertEqual(command[0], 'xcrun')
            path = Path(command[-1])
            if command[1:3] == ['lipo', '-archs']:
                if path == shim:
                    return ' '.join(slices)
                return staged['archs'] if path.name == shim.name else 'arm64'
            if command[1] == 'vtool':
                if path == shim:
                    if '-arch' in command:
                        return slices[command[command.index('-arch') + 1]]
                    return ''.join(slices.values())
                return staged['build'] if path.name == shim.name else ios
            self.assertEqual(command[1:3], ['otool', '-D'])
            return f'{path.name}:\n@rpath/{path.name}.framework/{path.name}\n'

        def thin(command, *, check):
            self.assertTrue(check)
            self.assertEqual(command[:-1], ['xcrun', 'lipo', str(shim), '-thin', 'arm64', '-output'])
            output = Path(command[-1])
            self.assertNotIn(self.app, output.parents)
            output.write_bytes(b'arm64 device')

        with patch('subprocess.check_output', side_effect=inspect), patch('subprocess.run', side_effect=thin):
            ios_package.package(self.app, self.out)
            with ZipFile(self.out) as ipa:
                name = 'Payload/Runner.app/Frameworks/' + shim.name
                self.assertEqual(ipa.read(name), b'arm64 device')
                self.assertTrue((ipa.getinfo(name).external_attr >> 16) & 0o111)
            previous = self.out.read_bytes()
            for key, invalid in (('archs', 'arm64e'), ('archs', 'arm64 x86_64'),
                                 ('build', ios.replace('IOS', 'IOSSIMULATOR')),
                                 ('build', ios.replace('12.2', '16.0'))):
                with self.subTest(key=key, invalid=invalid), patch.dict(staged, {key: invalid}):
                    with self.assertRaises(ValueError):
                        ios_package.package(self.app, self.out)
            for bad in ({'arm64e': ios}, {'arm64': ios, 'x86_64': ios},
                        {'arm64': ios, 'arm64e': ios.replace('IOS', 'MACOS')},
                        {'arm64': ios.replace('12.2', '15.1'), 'arm64e': ios}):
                with self.subTest(slices=bad), patch.dict(slices, bad, clear=True):
                    with self.assertRaises(ValueError):
                        ios_package.package(self.app, self.out)
            self.assertEqual(self.out.read_bytes(), previous)
            self.assertEqual(shim.read_bytes(), b'universal')
            with patch.dict(slices, {'arm64': ios}, clear=True), patch('subprocess.run') as lipo:
                shim.write_bytes(b'already thin')
                ios_package.package(self.app, self.out)
                lipo.assert_not_called()
                with ZipFile(self.out) as ipa:
                    self.assertEqual(ipa.read(name), b'already thin')

    def test_rust_binary_install_name_matches_runtime_lookup(self):
        build = '      cmd LC_BUILD_VERSION\n platform IOS\n    minos 15.0\n      sdk 26.0\n'
        expected = '@rpath/libomnira_engine.framework/libomnira_engine'
        for identity in (expected, 'libomnira_engine.dylib', '@rpath/Other.framework/Other', ''):
            with self.subTest(identity=identity), patch('subprocess.check_output', side_effect=[
                build, 'arm64\n', f'libomnira_engine:\n{identity}\n'
            ]) as inspect:
                if identity == expected:
                    self.assertEqual(ios_package.device_architectures(self.engine), 'arm64')
                    inspect.assert_called_with(['xcrun', 'otool', '-D', str(self.engine)], text=True)
                else:
                    with self.assertRaisesRegex(ValueError, 'install name'):
                        ios_package.device_architectures(self.engine)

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

    def test_rejects_nested_code_test_resources_and_private_data(self):
        for item in ('Frameworks/Player.framework/Hidden.framework/Hidden',
                     'PlugIns/Test.appex/Info.plist', 'Backup.app/Runner',
                     'Frameworks/integration_test.framework/integration_test',
                     'integration_test_integration_test.bundle/PrivacyInfo.xcprivacy',
                     'Frameworks/App.framework/flutter_assets/fixtures/source.json',
                     'Frameworks/App.framework/flutter_assets/playground/index.html',
                     'Frameworks/App.framework/flutter_assets/Omnira-2026-12-30.nrb',
                     'omnira-server', 'omnira-source.exe', 'old.dylib'):
            with self.subTest(item=item), tempfile.TemporaryDirectory(dir=self.app) as root:
                path = Path(root) / item
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b'private')
                with self.assertRaises(ValueError):
                    self.package()
        self.assertFalse(self.out.exists())

    def test_rejects_statically_linked_integration_plugin_and_unusable_runtime(self):
        runner = self.app / 'Runner'
        runner.write_bytes(b'runner\0plugins.flutter.io/integration_test\0')
        with self.assertRaisesRegex(ValueError, 'integration_test'):
            self.package()
        runner.write_bytes(b'runner')
        runtime = self.app / 'Frameworks/libswiftCore.dylib'
        runtime.write_bytes(b'simulator')
        with self.assertRaises(ValueError):
            ios_package.package(self.app, self.out, lambda path: 'x86_64' if path == runtime else 'arm64')
        self.assertFalse(self.out.exists())

    def test_rejects_unrelated_output_before_overwriting_it(self):
        self.out = self.root / 'private.txt'
        self.out.write_bytes(b'keep')
        with self.assertRaises(ValueError):
            self.package()
        self.assertEqual(self.out.read_bytes(), b'keep')


if __name__ == '__main__':
    unittest.main()
