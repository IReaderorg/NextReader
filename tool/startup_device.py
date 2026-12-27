"""Android transport for a single, identified synthetic startup APK."""
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import tempfile

import owned_files
from render_report import fields, number, require, unique

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = 'dev.nextreader.app.probe.startup'
COMPONENT = PACKAGE + '/.StartupActivity'
MAX_APK = 384 * 1024 * 1024
NONCE = re.compile('[0-9a-f]{32}')
DIGEST = re.compile('[0-9a-f]{64}')


def token(value):
    require(type(value) is str and NONCE.fullmatch(value), 'invalid_nonce')


def identity(row, package=PACKAGE):
    fields(row, ('package','versionCode','scope','signer','owner'))
    require(row['package'] == package, 'wrong_package')
    number(row['scope'], 1, 1, True)
    number(row['versionCode'], 1, 2**31-1, True)
    token(row['owner'])
    require(type(row['signer']) is str and DIGEST.fullmatch(row['signer']), 'invalid_signer')
    return row


def upgrade_allowed(old, new):
    require(all(old[key] == new[key] for key in ('package','versionCode','scope','signer'))
            and old['owner'] != new['owner'], 'incompatible_upgrade')


def installed_path(raw, package=PACKAGE):
    match = re.fullmatch(r'package:(/data/app/(?:~~[a-zA-Z0-9=_-]{1,128}/)?'
                         + re.escape(package) + r'-[a-zA-Z0-9=_-]{1,128}/base\.apk)', raw)
    require(match, 'unexpected_install_scope')
    return match[1]


def installed_digest(raw, path):
    match = re.fullmatch(r'([a-f0-9]{64})\s{1,2}' + re.escape(path), raw)
    require(match, 'unknown_install')
    return match[1]


def digest(path):
    require(owned_files.plain(path) and 0 < path.stat().st_size <= MAX_APK, 'missing_apk')
    with path.open('rb') as source:
        return hashlib.file_digest(source, 'sha256').hexdigest()


def verified_copy(home, expected):
    require(type(expected) is str and DIGEST.fullmatch(expected), 'invalid_apk_digest')
    path = home / (expected + '.apk')
    require(digest(path) == expected, 'unknown_install')
    return path


def preserve(home, source):
    expected = digest(source)
    target = home / (expected + '.apk')
    if not owned_files.plain(target):
        with tempfile.TemporaryDirectory(dir=home) as stage:
            partial = Path(stage)/'startup.apk'
            with source.open('rb') as original, partial.open('xb') as copy:
                if os.name == 'posix':
                    os.fchmod(copy.fileno(), 0o600)
                remaining = MAX_APK + 1
                while part := original.read(min(remaining, 1024*1024)):
                    remaining -= len(part)
                    require(remaining, 'oversize')
                    copy.write(part)
                copy.flush()
                os.fsync(copy.fileno())
            require(digest(partial) == expected, 'build_changed')
            # Same-volume, no-clobber publication in the private tool directory.
            if os.name == 'nt':
                # Windows rename fails if the destination appeared first.
                partial.rename(target)
            else:
                target.hardlink_to(partial)
    return verified_copy(home, expected)


def command(args, *, wait=20, quiet=False):
    result = subprocess.run(args, cwd=ROOT, timeout=wait, check=False,
                            stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            stdout=subprocess.DEVNULL if quiet else subprocess.PIPE)
    require(result.returncode == 0, 'probe_command_failed')
    raw = result.stdout or b''
    require(len(raw) <= 1024 * 1024, 'oversize')
    return raw.decode('utf-8-sig', 'replace').strip()


def script(name, *args, **options):
    shell = shutil.which('pwsh') or shutil.which('powershell')
    require(shell and name in ('check-android-package.ps1','install-android.ps1'))
    return command([shell,'-NoProfile','-NonInteractive','-File',str(ROOT/'tool'/name),*args], **options)


def inspect(path):
    result = script('check-android-package.ps1', '-Apk', str(path), '-Startup', wait=60)
    return identity(json.loads(result, object_pairs_hook=unique))


class Device:
    def __init__(self, serial):
        require(re.fullmatch(r'[0-9A-Za-z][0-9A-Za-z_.:-]{0,127}', serial)
                and not serial.lower().startswith('emulator-'), 'explicit_device_required')
        self.serial = serial
        self.user = None

    def adb(self, *args, **options):
        return command(['adb','-s',self.serial,*args], **options)

    def shell(self, *args, **options):
        return self.adb('shell',*args, **options)

    def authorize(self):
        require(self.adb('get-state') == 'device', 'device_unavailable')
        require(self.shell('getprop','ro.product.cpu.abi') == 'arm64-v8a', 'arm64_required')
        api = self.shell('getprop','ro.build.version.sdk')
        require(re.fullmatch(r'[0-9]{2,3}',api) and int(api) >= 28,'android_api_28_required')
        for key in ('ro.kernel.qemu','ro.boot.qemu'):
            require(self.shell('getprop',key) in ('','0'), 'physical_device_required')
        self.user = self.shell('am','get-current-user')
        require(re.fullmatch('[0-9]{1,6}', self.user), 'unknown_user')

    def installed(self):
        require(self.user and self.shell('am','get-current-user') == self.user, 'user_changed')
        entry = self.shell('pm','list','packages','--user',self.user,PACKAGE)
        if not entry:
            return None
        require(entry == 'package:' + PACKAGE, 'unknown_install')
        path = installed_path(self.shell('pm','path','--user',self.user,PACKAGE))
        return installed_digest(self.shell('toybox','sha256sum',path),path)

    def pid(self):
        # A disconnected adb also exits 1 with empty stdout. Only the device
        # can confirm that pidof ran and found no matching process.
        pid = self.shell(f'pidof {PACKAGE} || {{ [ "$?" = 1 ] && echo stopped; }}')
        if pid == 'stopped':
            return ''
        require(re.fullmatch(r'[1-9][0-9]{0,8}',pid), 'unknown_process')
        return pid

    def build(self, home):
        owner = secrets.token_hex(16)
        script('install-android.ps1','-Device',self.serial,'-StartupBuild',
               '-ProbeId',owner,'-ProbeMode','profile',wait=1200,quiet=True)
        folder = ROOT
        for part in ('app','build','app','outputs','flutter-apk'):
            folder /= part
            require(owned_files.plain(folder,directory=True), 'unsafe_output')
        path = preserve(home, folder/'app-profile.apk')
        row = inspect(path)
        require(row['owner'] == owner, 'stale_build')
        return path, row

    def install(self, path, previous):
        require(self.installed() == previous and not self.pid(), 'install_scope_changed')
        require(digest(path) == path.stem, 'build_changed')
        # -R explicitly disallows replacement. -r is reserved for an upgrade
        # of a paired, signed and verified synthetic installation.
        self.adb('install','--no-streaming','--user',self.user,
                 '-R' if previous is None else '-r','-t',str(path),wait=180)
        require(self.installed() == path.stem, 'install_mismatch')
