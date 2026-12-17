import 'dart:async';

import 'package:nextreader/features/security/domain/app_lock.dart';

import 'session_case.dart' show TestVault, TestVerifier, check;

Future<void> main() async {
  var now = Duration.zero;
  final vault = TestVault();
  final verifier = TestVerifier();
  final session = AppLock(vault, verifier, clock: () => now);
  await session.open();
  await session.setSecret(SecretKind.pin, '5368');
  int prompts = 0;
  Future<bool> accept() async {
    prompts++;
    return true;
  }

  bool denied = false;
  try {
    await session.setDeviceUnlock(true, '4321', accept);
  } on LockFailure {
    denied = true;
  }
  check(
    denied && prompts == 0 && !vault.saved.deviceUnlock,
    'require correct PIN',
  );
  await session.setDeviceUnlock(true, '5368', accept);
  check(
    prompts == 1 && vault.saved.deviceUnlock,
    'prove device method before enabling',
  );
  session.lockNow();
  final approval = Completer<bool>();
  final stale = session.unlockDevice(() => approval.future);
  session.background();
  session.resume();
  approval.complete(true);
  check(!await stale && session.locked, 'discard late device reply');
  check(!await session.unlockDevice(() async => false), 'reject cancelled');
  check(await session.unlockDevice(accept) && !session.locked, 'unlock');
  await session.setDeviceUnlock(false, '5368', accept);
  session.lockNow();
  check(
    !await session.unlockDevice(accept) && prompts == 2,
    'disabled method cannot be used',
  );
  for (var i = 0; i < 5; i++) {
    check(!await session.unlock('1111'), 'wrong PIN');
  }
  final before = verifier.calls;
  check(
    session.retryIn > Duration.zero &&
        !await session.unlock('5368') &&
        verifier.calls == before,
    'temporary cooldown',
  );
  now += const Duration(minutes: 1);
  check(await session.unlock('5368'), 'allow retry after cooldown');
}
