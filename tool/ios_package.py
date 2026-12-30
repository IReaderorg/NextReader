"""Package Flutter's unsigned iPhoneOS output without provisioning or exporting."""

from pathlib import Path
import argparse
import hashlib
import json
import os
import plistlib
import re
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile


def device_architectures(path):
    result = subprocess.check_output(['xcrun', 'vtool', '-show-build', str(path)], text=True)
    if not re.search(r'^\s*platform IOS\s*$', result, re.MULTILINE):
        raise ValueError('Expected an iPhoneOS device binary')
    return subprocess.check_output(['xcrun', 'lipo', '-archs', str(path)], text=True).strip()


def check_engine_binding(assets, engine):
    # A present framework alone doesn't bind the library URI from app/hook/build.dart.
    uri = 'package:omnira/bridge/generated/frb_generated.io.dart'
    try:
        with (assets / 'NativeAssetsManifest.json').open(encoding='utf-8') as file:
            binding = json.load(file)['native-assets']['ios_arm64'][uri]
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise ValueError('Missing or invalid iOS Rust binding') from error
    if binding != ['absolute', f'@rpath/{engine}.framework/{engine}']:
        raise ValueError('Rust binding does not match the embedded framework')


def package(app, out, architectures=device_architectures):
    if (app.name != 'Runner.app' or app.is_symlink() or (app / 'Info.plist').is_symlink() or
            app.resolve() in out.resolve().parents):
        raise ValueError('Expected a separate Runner.app and output directory')
    with (app / 'Info.plist').open('rb') as info:
        settings = plistlib.load(info)
    if (settings.get('CFBundleSupportedPlatforms') != ['iPhoneOS'] or
            settings.get('CFBundleIdentifier') != 'dev.omnira.app' or
            settings.get('CFBundleExecutable') != 'Runner' or
            not settings.get('CFBundleShortVersionString') or not settings.get('CFBundleVersion')):
        raise ValueError('Expected an Omnira device release')
    for key in ('NSLocalNetworkUsageDescription', 'NSFaceIDUsageDescription'):
        if not isinstance(settings.get(key), str) or not settings[key].strip():
            raise ValueError(f'Missing iOS purpose string for {key}')
    files = []
    for item in sorted(app.rglob('*')):
        name = item.name.lower()
        if (item.is_symlink() or name.startswith('.env') or
                re.search(r'\.(?:db|sqlite3?)(?:-wal|-shm|-journal)?$', name) or
                name.endswith(('.mobileprovision', '.wasm', '.p12', '.pem', '.p8',
                               '.jks', '.keystore', '.xctest', '.dill', '.pfx', '.key', '.keychain-db',
                               '.dsym', '.debug.dylib')) or
                (item.is_file() and name in {'omnira-source', 'omnira_source', 'omnira', 'omnira_server',
                         'kernel_blob.bin', 'vm_snapshot_data', 'isolate_snapshot_data', '__preview.dylib'}) or
                (item.parent == app and name == '_codesignature')):
            raise ValueError('Unexpected signing, development, link or private files in bundle')
        if item.is_file():
            files.append(item)
    frameworks = app / 'Frameworks'
    assets = frameworks / 'App.framework' / 'flutter_assets'
    if not assets.is_dir():
        raise ValueError('Flutter assets are missing')
    engines = [name for name in ('omnira_engine', 'libomnira_engine')
               if (frameworks / (name + '.framework')).is_dir()]
    if len(engines) != 1:
        raise ValueError('Expected one Flutter native-assets Rust framework')
    check_engine_binding(assets, engines[0])
    # Check plugin frameworks as well as Flutter and the native Rust asset.
    bundles = {'App', 'Flutter', *engines, *(path.stem for path in frameworks.glob('*.framework'))}
    binaries = {app / 'Runner', *(frameworks / (name + '.framework') / name for name in bundles)}
    for binary in sorted(binaries):
        if not binary.is_file() or not binary.stat().st_size or architectures(binary) != 'arm64':
            raise ValueError('Missing or non-arm64 binary: ' + binary.name)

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
    parser.add_argument('app', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    check = subprocess.run(['codesign', '-d', str(args.app)], capture_output=True, text=True)
    if check.returncode == 0 or 'not signed at all' not in check.stderr:
        parser.error('Refusing to package an app with a signature or unknown signing state')
    package(args.app, args.output)
    digest = hashlib.sha256()
    with args.output.open('rb') as ipa:
        for block in iter(lambda: ipa.read(1024 * 1024), b''):
            digest.update(block)
    checksum = digest.hexdigest() + '  ' + args.output.name
    args.output.with_suffix('.ipa.sha256').write_text(checksum + '\n', encoding='ascii')
    print(checksum)


if __name__ == '__main__':
    main()
