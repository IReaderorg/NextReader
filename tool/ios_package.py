"""Build or package Flutter's unsigned iPhoneOS output without provisioning or exporting."""

from contextlib import contextmanager
from pathlib import Path
import argparse
import hashlib
import json
import mmap
import os
import plistlib
import re
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile


DEPLOYMENT_TARGET = (15, 0, 0)
ENGINE_NAMES = ('omnira_engine', 'libomnira_engine')


def engine_install_name(name):
    return f'@rpath/{name}.framework/{name}'


@contextmanager
def build_input(path, contents):
    # Keep the original Flutter output intact for development and device tests.
    if path.is_symlink():
        raise ValueError('Unexpected link in generated iOS build inputs')
    with tempfile.TemporaryDirectory(dir=path.parent) as temp:
        original = path.rename(Path(temp) / 'original')
        try:
            path.write_text(contents, encoding='utf-8')
            yield
            if path.read_text(encoding='utf-8') != contents:
                raise ValueError('iOS plugin inputs changed during the unsigned build')
        finally:
            original.replace(path)


def build_device(project, version):
    # Flutter 3.50.3 injectPlugins still includes dev-only plugins on Darwin.
    # Stage only the two native build inputs from the locked pub get. --no-pub
    # keeps Flutter from regenerating them between this check and Xcode.
    ios = project / 'ios'
    objc = ios / 'Runner/GeneratedPluginRegistrant.m'
    swift = ios / 'Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift'
    registration = objc.read_text(encoding='utf-8').replace(
        '#if __has_include(<integration_test/IntegrationTestPlugin.h>)\n'
        '#import <integration_test/IntegrationTestPlugin.h>\n'
        '#else\n@import integration_test;\n#endif\n', ''
    ).replace('  [IntegrationTestPlugin registerWithRegistrar:'
              '[registry registrarForPlugin:@"IntegrationTestPlugin"]];\n', '')
    package = re.sub(
        r'^[ \t]*\.(?:package\(name: "integration_test", path: "[^"\n]+"\)|'
        r'product\(name: "integration-test", package: "integration_test"\)),?\n',
        '', swift.read_text(encoding='utf-8'), flags=re.MULTILINE)
    if re.search(r'integration[_-]?test', registration + package, re.IGNORECASE):
        raise ValueError('Unrecognized iOS integration_test dependency')
    for plugin in ('FilePickerPlugin', 'FlutterSecureStorageDarwinPlugin', 'InAppWebViewFlutterPlugin',
                   'LocalAuthPlugin', 'SharedPreferencesPlugin', 'URLLauncherPlugin'):
        if registration.count(f'[{plugin} registerWithRegistrar:[registry registrarForPlugin:@"{plugin}"]]') != 1:
            raise ValueError('Missing or duplicate iOS registration: ' + plugin)
    with build_input(objc, registration), build_input(swift, package):
        subprocess.run(['flutter', 'build', 'ios', '--no-pub', '--release', '--no-codesign',
                        '--dart-define=APP_VERSION=' + version], cwd=project, check=True)


def ios_version(value):
    if not isinstance(value, str) or not re.fullmatch(r'[1-9][0-9]*(?:\.[0-9]+){0,2}', value):
        raise ValueError('Missing or invalid iOS deployment target')
    parts = tuple(map(int, value.split('.')))
    return parts + (0,) * (3 - len(parts))


def device_architectures(path):
    result = subprocess.check_output(['xcrun', 'vtool', '-show-build', str(path)], text=True)
    platforms = re.findall(r'^[ \t]*platform[ \t]+(\S+)', result, re.MULTILINE)
    minimum = re.findall(r'^[ \t]*minos[ \t]+(\S+)', result, re.MULTILINE)
    if platforms != ['IOS'] or len(minimum) != 1 or ios_version(minimum[0]) > DEPLOYMENT_TARGET:
        raise ValueError('Expected an iOS 15 compatible device binary: ' + path.name)
    archs = subprocess.check_output(['xcrun', 'lipo', '-archs', str(path)], text=True).strip()
    if path.name in ENGINE_NAMES:
        identity = subprocess.check_output(['xcrun', 'otool', '-D', str(path)], text=True)
        if identity.splitlines()[1:] != [engine_install_name(path.name)]:
            raise ValueError('Rust framework install name does not match the device binding')
    return archs


def framework_binary(bundle):
    try:
        with (bundle / 'Info.plist').open('rb') as info:
            settings = plistlib.load(info)
    except (OSError, plistlib.InvalidFileException) as error:
        raise ValueError('Missing or invalid framework metadata: ' + bundle.name) from error
    if (not isinstance(settings, dict) or settings.get('CFBundlePackageType') != 'FMWK' or
            settings.get('CFBundleExecutable') != bundle.stem or
            ios_version(settings.get('MinimumOSVersion')) > DEPLOYMENT_TARGET or
            (bundle.stem == 'Flutter' and settings.get('BuildMode') != 'release')):
        raise ValueError('Incompatible device framework: ' + bundle.name)
    return bundle / bundle.stem


def check_engine_binding(assets, engine):
    # A present framework alone doesn't bind the library URI from app/hook/build.dart.
    uri = 'package:omnira/bridge/generated/frb_generated.io.dart'
    try:
        with (assets / 'NativeAssetsManifest.json').open(encoding='utf-8') as file:
            binding = json.load(file)['native-assets']['ios_arm64'][uri]
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise ValueError('Missing or invalid iOS Rust binding') from error
    if binding != ['absolute', engine_install_name(engine)]:
        raise ValueError('Rust binding does not match the embedded framework')


def package(app, out, architectures=device_architectures):
    if (out.suffix != '.ipa' or out.is_symlink() or out.with_suffix('.ipa.sha256').is_symlink() or
            app.name != 'Runner.app' or app.is_symlink() or (app / 'Info.plist').is_symlink() or
            app.resolve() in out.resolve().parents):
        raise ValueError('Expected a separate Runner.app and output directory')
    with (app / 'Info.plist').open('rb') as info:
        settings = plistlib.load(info)
    if (settings.get('CFBundleSupportedPlatforms') != ['iPhoneOS'] or
            ios_version(settings.get('MinimumOSVersion')) != DEPLOYMENT_TARGET or
            settings.get('CFBundleIdentifier') != 'dev.omnira.app' or
            settings.get('CFBundleExecutable') != 'Runner' or
            not settings.get('CFBundleShortVersionString') or not settings.get('CFBundleVersion')):
        raise ValueError('Expected an Omnira device release')
    for key in ('NSLocalNetworkUsageDescription', 'NSFaceIDUsageDescription'):
        if not isinstance(settings.get(key), str) or not settings[key].strip():
            raise ValueError(f'Missing iOS purpose string for {key}')
    frameworks = app / 'Frameworks'
    files = []
    dylibs = set()
    for item in sorted(app.rglob('*')):
        name = item.name.lower()
        if name.endswith('.dylib'):
            if item.parent != frameworks or not re.fullmatch(r'libswift[A-Za-z0-9_]+\.dylib', item.name):
                raise ValueError('Unexpected loose dynamic library')
            dylibs.add(item)
        if (item.is_symlink() or name.startswith('.env') or
                name in {'fixtures', 'playground', 'integration_test'} or
                name.startswith(('integration_test_', 'integration_test.', 'integration-test.')) or
                (name.endswith('.framework') and item.parent != frameworks) or
                re.search(r'\.(?:db|sqlite3?)(?:-wal|-shm|-journal)?$', name) or
                name.endswith(('.mobileprovision', '.wasm', '.p12', '.pem', '.p8',
                               '.jks', '.keystore', '.xctest', '.dill', '.pfx', '.key', '.keychain-db',
                               '.dsym', '.app', '.appex', '.xcframework', '.exe', '.nrb')) or
                (item.is_file() and name in {'omnira-source', 'omnira_source', 'omnira', 'omnira_server', 'omnira-server',
                         'kernel_blob.bin', 'vm_snapshot_data', 'isolate_snapshot_data', '__preview.dylib'}) or
                (item.parent == app and name == '_codesignature')):
            raise ValueError('Unexpected signing, development, link or private files in bundle')
        if item.is_file():
            files.append(item)
    assets = frameworks / 'App.framework' / 'flutter_assets'
    if not assets.is_dir():
        raise ValueError('Flutter assets are missing')
    engines = [name for name in ENGINE_NAMES if (frameworks / (name + '.framework')).is_dir()]
    if len(engines) != 1:
        raise ValueError('Expected one Flutter native-assets Rust framework')
    check_engine_binding(assets, engines[0])
    # Check plugin frameworks as well as Flutter and the native Rust asset.
    bundles = {'App', 'Flutter', *engines, *(path.stem for path in frameworks.glob('*.framework'))}
    binaries = {app / 'Runner', *dylibs,
                *(framework_binary(frameworks / (name + '.framework')) for name in bundles)}
    for binary in sorted(binaries):
        if not binary.is_file() or not binary.stat().st_size or architectures(binary) != 'arm64':
            raise ValueError('Missing or non-arm64 binary: ' + binary.name)
    # SwiftPM links plugins statically. A clean framework list isn't sufficient.
    with (app / 'Runner').open('rb') as runner, mmap.mmap(runner.fileno(), 0, access=mmap.ACCESS_READ) as code:
        if code.find(b'plugins.flutter.io/integration_test') >= 0:
            raise ValueError('Unexpected integration_test plugin linked into Runner')

    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent) as temp:
        staged = Path(temp) / 'device.ipa'
        with ZipFile(staged, 'w', compression=ZIP_DEFLATED, compresslevel=6) as archive:
            for item in files:
                name = 'Payload/Runner.app/' + item.relative_to(app).as_posix()
                archive.write(item, name)
                if item in binaries or os.access(item, os.X_OK):
                    entry = archive.getinfo(name)
                    entry.create_system = 3
                    entry.external_attr |= 0o755 << 16
        with ZipFile(staged) as archive:
            if archive.testzip() is not None:
                raise ValueError('Damaged IPA')
        staged.replace(out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-version', help='Build the locked device project with this APP_VERSION first')
    parser.add_argument('app', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    if args.build_version:
        project = Path(__file__).resolve().parents[1] / 'app'
        if args.app.resolve() != project / 'build/ios/iphoneos/Runner.app':
            parser.error('Expected the Flutter iPhoneOS output path')
        build_device(project, args.build_version)
        with (args.app / 'Info.plist').open('rb') as info:
            if plistlib.load(info).get('CFBundleShortVersionString') != args.build_version:
                parser.error('Device version does not match APP_VERSION')
    check = subprocess.run(['codesign', '-d', str(args.app)], capture_output=True, text=True)
    if check.returncode == 0 or 'not signed at all' not in check.stderr:
        parser.error('Refusing to package an app with a signature or unknown signing state')
    package(args.app, args.output)
    digest = hashlib.sha256()
    with args.output.open('rb') as ipa:
        for block in iter(lambda: ipa.read(1024 * 1024), b''):
            digest.update(block)
    checksum = digest.hexdigest() + '  ' + args.output.name
    with tempfile.TemporaryDirectory(dir=args.output.parent) as temp:
        staged = Path(temp) / 'device.ipa.sha256'
        staged.write_text(checksum + '\n', encoding='ascii')
        staged.replace(args.output.with_suffix('.ipa.sha256'))
    print(checksum)


if __name__ == '__main__':
    main()
