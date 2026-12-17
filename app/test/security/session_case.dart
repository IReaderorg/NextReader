import 'dart:async';

import 'package:nextreader/features/security/domain/app_lock.dart';

final class TestVault implements PrivacyRepository {
  PrivacyProfile saved = const PrivacyProfile();
  bool fail = false;
  @override
  Future<PrivacyProfile> load() async {
    if (fail) throw StateError('vault offline');
    return saved;
  }

  @override
  Future<void> save(PrivacyProfile value) async {
    if (fail) throw StateError('vault offline');
    saved = value;
  }
}

final class TestVerifier implements LocalVerifier {
  Completer<bool>? reply;
  int calls = 0;
  @override
  Future<String> create(String secret) async =>
      'fake-record-${secret.hashCode}';
  @override
  Future<bool> check(String secret, String verifier) async {
    calls++;
    return reply?.future ?? await create(secret) == verifier;
  }
}

void check(bool value, String why) {
  if (!value) throw StateError(why);
}

Future<void> main() async {
  final store = TestVault();
  final verifier = TestVerifier();
  Duration elapsed = Duration.zero;
  AppLock create() => AppLock(store, verifier, clock: () => elapsed);
  final lock = create();
  check(lock.locked && !lock.ready, 'hidden before vault read');
  await lock.open();
  check(!lock.locked && lock.ready, 'off by default');
  check(
    !SecretKind.pin.accepts('123') &&
        !SecretKind.pin.accepts('1234567') &&
        !SecretKind.pin.accepts('abcd') &&
        SecretKind.pin.accepts('123456'),
    'PIN rules',
  );
  check(
    !SecretKind.password.accepts('123') &&
        SecretKind.password.accepts('book 雪'),
    'password rules',
  );
  await lock.setSecret(SecretKind.pin, '4567');
  check(!lock.locked && lock.profile.protected, 'setup keeps session');
  await lock.setAdultLock(true, '4567');
  check(lock.adultLocked, 'lock restricted sources immediately');
  await lock.unlockAdult('4567');
  check(!lock.adultLocked, 'open for this session only');
  final next = create();
  await next.open();
  check(next.locked, 'lock on fresh launch');
  check(!await next.unlock('0000') && next.locked, 'reject wrong PIN');
  check(await next.unlock('4567') && !next.locked, 'unlock with PIN');
  check(next.adultLocked, 'app authentication is separate');
  bool denied = false;
  try {
    await next.setAdultLock(false, '1234');
  } on LockFailure {
    denied = true;
  }
  check(denied && next.adultLocked, 'current PIN required to disable');
  await next.unlockAdult('4567');
  denied = false;
  try {
    await next.setSecret(SecretKind.password, 'changed');
  } on LockFailure {
    denied = true;
  }
  check(denied, 'changing a credential requires reauthentication');
  await next.setSecret(SecretKind.password, 'changed', current: '4567');
  check(next.adultLocked, 'changed credential invalidates grants');
  next.background();
  next.resume();
  check(next.locked, 'immediate relock');
  verifier.reply = Completer<bool>();
  final delayed = next.unlock('changed');
  next.background();
  next.resume();
  verifier.reply!.complete(true);
  check(!await delayed && next.locked, 'reject stale verification');
  verifier.reply = null;
  check(await next.unlock('changed'), 'password accepted');
  await next.changePrivacy(hideCovers: true, delay: LockDelay.minute);
  await next.unlockAdult('changed');
  next.background();
  elapsed += const Duration(seconds: 50);
  next.resume();
  check(
    !next.locked && next.adultLocked,
    'short return requires reauthorization of adult sources',
  );
  verifier.reply = Completer<bool>();
  final stale = next.unlockAdult('changed');
  next.background();
  next.resume();
  verifier.reply!.complete(true);
  denied = false;
  try {
    await stale;
  } on LockFailure {
    denied = true;
  }
  verifier.reply = null;
  check(denied && next.adultLocked, 'stale verification');
  await next.setDeviceUnlock(true, 'changed', () async => true);
  check(next.profile.adultLock, 'unrelated preferences preserve policy');
  next.background();
  elapsed += const Duration(minutes: 1);
  next.resume();
  check(next.locked, 'lock after grace period');
  check(await next.unlock('changed'), 'reopen');
  store.fail = true;
  bool failed = false;
  try {
    await next.changePrivacy(hideCovers: false);
  } on StateError {
    failed = true;
  }
  check(failed && next.profile.hideCovers, 'failed write keeps policy');
  final broken = create();
  try {
    await broken.open();
  } on StateError {
    check(!broken.ready, "do not silently disable a failed vault");
  }
  check(
    !broken.ready && broken.locked,
    'cannot bypass unavailable secure storage',
  );
  store.fail = false;
  await next.disable('changed');
  final off = create();
  await off.open();
  check(
    !off.locked &&
        off.profile.hideCovers &&
        !off.profile.protected &&
        !off.profile.adultLock,
    'disable leaves unrelated settings intact',
  );
}
