"""Synthetic host tests. No Android tooling, service, network or real device."""
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch, Mock

import startup_device as device
import startup_probe as probe
from render_report import Invalid

OWNER = '4' * 32
NONCE = 'b' * 32
SIGNER = 'a' * 64
DIGEST = '3' * 64
APK = f'/data/app/~~abc==/{device.PACKAGE}-r8e_4-/base.apk'


def identity(**changes):
    return dict(dict(package=device.PACKAGE, versionCode=1, signer=SIGNER,
                     owner=OWNER, scope=1), **changes)


def sample(condition):
    return dict(version=1, kind='sample', iteration=1, condition=condition,
                fixture=1, books=24, chapters=72, paragraphs=420,
                widthPx=1080, heightPx=2320, pixelRatio=2.5, textScale=1, displayHz=60,
                clockBoundUs=1800, guardUs=3400, observerUs=7000, firstFrameUs=350000,
                shelfUs=740000, bookUs=350000, chapterUs=78000, interactiveUs=330000,
                reopenUs=87000, reopenInteractiveUs=324000, rssBytes=145000000,
                peakRssBytes=190000000)


def line(row, token=NONCE):
    return 'I/flutter ( 412): NextReader startup ' + token + ' ' + json.dumps(row)


class Scope(unittest.TestCase):
    def test_explicit_physical_selection_and_exact_scoped_path(self):
        for bad in ['', 'emu;id', 'a b', 'emulator-5554', '-s', 'a\n',
                    '../other', '127.0.0.1:5555;anything']:
            with self.assertRaises(Invalid):
                device.Device(bad)
        self.assertEqual(device.installed_path('package:' + APK), APK)
        for bad in [APK, 'package:' + APK + '\npackage:other',
                    'package:' + APK.replace('.probe.startup', ''),
                    'package:' + APK.replace('base.apk', 'base.apk;true'),
                    'package:' + APK.replace('base.apk', '../base.apk')]:
            with self.assertRaises(Invalid):
                device.installed_path(bad)
        self.assertEqual(device.installed_digest(f'{DIGEST}  {APK}', APK), DIGEST)
        for bad in [f'{DIGEST}  {APK}x', 'abc', DIGEST, DIGEST + '\nextra']:
            with self.assertRaises(Invalid):
                device.installed_digest(bad, APK)

    def test_disconnected_adb_cannot_confirm_a_stopped_startup_probe(self):
        target = device.Device('synthetic')
        with patch.object(device.subprocess, 'run') as run:
            run.return_value = Mock(returncode=1, stdout=b'')
            with self.assertRaisesRegex(Invalid, 'probe_command_failed'):
                target.pid()
            run.return_value = Mock(returncode=1, stdout=b'stopped\n')
            with self.assertRaisesRegex(Invalid, 'probe_command_failed'):
                target.pid()
            run.return_value = Mock(returncode=0, stdout=b'')
            with self.assertRaisesRegex(Invalid, 'unknown_process'):
                target.pid()
            run.return_value = Mock(returncode=0, stdout=b'stopped\n')
            self.assertEqual(target.pid(), '')
            run.return_value = Mock(returncode=0, stdout=b'42\n')
            self.assertEqual(target.pid(), '42')

    def test_no_other_package_or_incompatible_upgrade(self):
        old = device.identity(identity())
        other = device.identity(identity(owner=NONCE))
        device.upgrade_allowed(old, other)
        for changed in [dict(package='dev.nextreader.app'), dict(package='dev.nextreader.app.probe'),
                        dict(scope=2), dict(scope=True), dict(owner=NONCE + 'x'),
                        dict(owner=''), dict(versionCode=True), dict(signer=''),
                        dict(signer='7' * 64), dict(versionCode=2)]:
            with self.assertRaises(Invalid):
                device.upgrade_allowed(old, device.identity(identity(**changed)))

    def test_guarded_archive_store_never_follows_aliased_files(self):
        with tempfile.TemporaryDirectory() as root:
            home = Path(root)
            source = home/'fixture.apk'
            source.write_bytes(b'package one')
            digest = hashlib.sha256(source.read_bytes()).hexdigest()
            path = device.preserve(home, source)
            self.assertEqual(path, home/(digest+'.apk'))
            self.assertEqual(device.verified_copy(home, digest), path)
            self.assertEqual(device.preserve(home, source), path)
            path.write_bytes(b'changed')
            with self.assertRaises(Invalid):
                device.verified_copy(home, digest)
            with self.assertRaises(Invalid):
                device.preserve(home, source)
            self.assertEqual(path.read_bytes(), b'changed')
            # The sandbox denies hardlink creation on some Windows volumes.
            # Exercise the actual owner with the metadata an alias would expose.
            meta = Mock(st_file_attributes=0,st_mode=source.lstat().st_mode,st_nlink=2)
            with patch.object(Path,'lstat',return_value=meta):
                with self.assertRaises((Invalid, ValueError)):
                    device.preserve(home, source)
            with self.assertRaises(Invalid):
                device.verified_copy(home, '../outsider')


    def test_only_fixed_failure_stages_can_reach_a_report(self):
        for stage in ['preferences', 'engine', 'open', 'seal', 'shelf', 'read', 'warm',
                      'upgrade', 'newer', 'health', 'totals', 'incomplete', 'missing']:
            with self.assertRaisesRegex(Invalid, '^startup_' + stage + '$'):
                probe.events([line(dict(version=1, kind='failed', stage=stage))], NONCE)
        for value in ['private name', NONCE, 3, ['secret'], {'key': 'sensitive'}]:
            with self.assertRaisesRegex(Invalid, '^incomplete_probe$'):
                probe.events([line(dict(version=1, kind='failed', stage=value))], NONCE)
        with self.assertRaisesRegex(Invalid, '^incomplete_probe$'):
            probe.events([line(dict(version=1, kind='failed'))], NONCE)

    def test_resuming_setup_requires_an_owned_copy_and_a_compatible_upgrade(self):
        target = Mock()
        target.pid.return_value = ''
        target.installed.return_value = DIGEST
        old = device.identity(identity())
        new = device.identity(identity(owner=NONCE))
        target.build.return_value = (Path('new.apk'), new)
        with patch.object(probe, 'verified_copy', side_effect=Invalid('unknown_install')):
            with self.assertRaisesRegex(Invalid, 'unknown_install'):
                probe.prepare(target, Path('.'), 'resume')
            target.install.assert_not_called()
        with patch.object(probe, 'verified_copy', return_value=Path('old.apk')), \
                patch.object(probe, 'inspect', return_value=old), \
                patch.object(probe, 'journey') as runner:
            target.build.return_value = (Path('new.apk'), device.identity(identity(signer='7' * 64, owner=NONCE)))
            with self.assertRaisesRegex(Invalid, 'incompatible_upgrade'):
                probe.prepare(target, Path('.'), 'resume')
            target.install.assert_not_called()
            target.build.return_value = (Path('new.apk'), new)
            probe.prepare(target, Path('.'), 'resume')
            target.install.assert_called_once_with(Path('new.apk'), DIGEST)
            self.assertEqual([x.args[2] for x in runner.call_args_list], ['resume', 'check'])

    def test_unknown_install_cannot_be_upgraded_before_marker_verification(self):
        target = Mock()
        target.pid.return_value = ''
        target.installed.return_value = DIGEST
        target.build.return_value = (Path('new.apk'),device.identity(identity(owner=NONCE)))
        with self.assertRaises(Invalid):
            probe.prepare(target,Path('.'),'fresh')
        target.build.assert_not_called()
        target.install.assert_not_called()
        with patch.object(probe,'verified_copy',return_value=Path('old.apk')), \
             patch.object(probe,'inspect',return_value=identity()), \
             patch.object(probe,'journey',side_effect=Invalid('refused')) as check:
            with self.assertRaises(Invalid):
                probe.prepare(target,Path('.'),'upgrade')
            self.assertEqual(check.call_args.args[2:],('check',0))
            target.install.assert_not_called()

    def test_verified_startup_may_exit_before_cleanup_but_cannot_change_pid(self):
        for current in ('', '15'):
            target = Mock(user='0')
            target.installed.return_value = DIGEST
            target.pid.side_effect = ['', '14', '14', current]
            target.shell.return_value = 'Status: ok'
            target.adb.return_value = line(dict(version=1, kind='verified', iteration=0))
            with patch.object(probe.secrets, 'token_hex', return_value=NONCE):
                if current:
                    with self.assertRaisesRegex(Invalid, 'cleanup_scope_changed'):
                        probe.journey(target, dict(digest=DIGEST, owner=OWNER), 'check', 0)
                else:
                    probe.journey(target, dict(digest=DIGEST, owner=OWNER), 'check', 0)
            self.assertEqual(target.shell.call_count, 1)
            self.assertEqual(target.shell.call_args.args[:2], ('am', 'start'))

    def test_exact_hash_is_required_before_post_launch_cleanup(self):
        target = Mock(user='0')
        target.installed.side_effect = [DIGEST, '0'*64]
        target.pid.side_effect = ['', '14', '14']
        target.shell.return_value = 'Status: ok\nTotalTime: 184'
        target.adb.return_value = line(dict(version=1,kind='verified',iteration=0))
        with patch.object(probe.secrets,'token_hex',return_value=NONCE):
            with self.assertRaisesRegex(Invalid,'cleanup_scope_changed'):
                probe.journey(target,dict(digest=DIGEST, owner=OWNER),'check',0)
        self.assertEqual(target.shell.call_count,1)
        self.assertEqual(target.shell.call_args.args[:2],('am','start'))


    def test_android_wait_timeout_requires_real_nonce_samples_and_omits_system_timing(self):
        target = Mock(user='0')
        target.installed.return_value = DIGEST
        target.pid.side_effect = ['', '14', '14', '14', '']
        target.shell.return_value = 'Status: timeout\nTotalTime: 11240'
        target.adb.return_value = '\n'.join([line(sample('cold')), line(sample('warm'))])
        with patch.object(probe.secrets, 'token_hex', return_value=NONCE):
            rows, system_ms = probe.journey(target, dict(digest=DIGEST, owner=OWNER), 'measure', 1)
        self.assertIsNone(system_ms)
        self.assertEqual(rows, [sample('cold'), sample('warm')])
        self.assertEqual(target.shell.call_args.args[-1], device.PACKAGE)

        target.pid.side_effect = ['', '14', '14', '14', '']
        target.adb.return_value = line(sample('cold'), OWNER)
        with patch.object(probe.secrets, 'token_hex', return_value=NONCE), \
                patch.object(probe.time, 'monotonic', side_effect=[0, 1, 120]), \
                patch.object(probe.time, 'sleep'), self.assertRaisesRegex(Invalid, 'probe_timed_out'):
            probe.journey(target, dict(digest=DIGEST, owner=OWNER), 'measure', 1)

    def test_subsequent_log_windows_can_lose_earlier_validated_samples(self):
        target = Mock(user='0')
        target.installed.return_value = DIGEST
        target.pid.side_effect = ['', '14', '14', '14', '14', '']
        target.shell.return_value = 'Status: ok\nTotalTime: 184'
        target.adb.side_effect = [line(sample('cold')), line(sample('warm'))]
        with patch.object(probe.secrets,'token_hex',return_value=NONCE), patch.object(probe.time,'sleep'):
            rows, system_ms = probe.journey(target,dict(digest=DIGEST, owner=OWNER),'measure',1)
        self.assertEqual(system_ms,184)
        self.assertEqual([r['condition'] for r in rows],['cold','warm'])
        self.assertEqual(target.shell.call_args.args, ('am','force-stop','--user','0',device.PACKAGE))


class Results(unittest.TestCase):
    def test_old_log_lines_never_authorize_the_current_run(self):
        good = line(dict(version=1, kind='verified', iteration=0))
        noise = ['other application', 'NextReader startup private',
                 good.replace(NONCE, OWNER)]
        self.assertEqual(probe.events(noise, NONCE), [])
        self.assertEqual(probe.events(noise+[good], NONCE)[0]['kind'], 'verified')
        for bad in [NONCE + 'x', '', 'A' * 32, 'nonce;cmd']:
            with self.assertRaises(Invalid):
                probe.events([good], bad)
        for bad in [good.replace('{', '{"kind":"extra",'), good + 'x',
                    good + '0'*4096, line({'version': True, 'kind':'failed'})]:
            with self.assertRaises(Invalid):
                probe.events([bad], NONCE)

    def test_reports_require_both_journeys_and_never_repeat_private_fields(self):
        rows = [sample('cold'), sample('warm')]
        result = probe.report(rows, lab=12, repeats=1)
        self.assertEqual(result['summary']['warm']['reopenUs']['p50Us'], 87000)
        self.assertEqual(result['summary']['cold']['shelfUs']['samples'], 1)
        for private in [OWNER, NONCE, APK, DIGEST, SIGNER]:
            self.assertNotIn(private, json.dumps(result))
        for bad in [[],rows[:1],rows[::-1],rows+rows]:
            with self.assertRaises(Invalid):
                probe.report(bad, lab=12, repeats=1)
        for change in [dict(condition='seed'), dict(chapters=0), dict(iteration=True),
                       dict(iteration=2), dict(shelfUs=22), dict(chapterUs=-1),
                       dict(displayHz=120), dict(textScale=float('nan')), dict(fixture=2),
                       dict(peakRssBytes=1), dict(clockBoundUs=500000),
                       dict(raw='private contents')]:
            with self.assertRaises(Invalid) as failure:
                probe.report([rows[0],dict(rows[1],**change)], lab=12, repeats=1)
            self.assertNotIn('private contents', str(failure.exception))


if __name__ == '__main__':
    unittest.main()
