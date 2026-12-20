import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/security/data/privacy_store.dart';
import 'package:nextreader/features/security/domain/app_lock.dart';

import 'session_case.dart' show TestVerifier;
import 'store_case.dart' show Box;

void main() {
  test(
    'revocation has to succeed before the vault can protect a library',
    () async {
      final vault = Box();
      var blocked = true;
      final store = PrivacyStore(
        vault,
        revokeBackups: () async {
          if (blocked) throw StateError('private failure');
        },
      );
      final lock = AppLock(store, TestVerifier());
      await lock.open();
      await expectLater(
        lock.setSecret(SecretKind.pin, '4567'),
        throwsA(isA<LockFailure>()),
      );
      expect(vault.raw, isNull);
      expect(lock.profile.protected, isFalse);
      blocked = false;
      await lock.setSecret(SecretKind.pin, '4567');
      await expectLater(
        lock.ifUnprotected(() async => fail('locked profile approved')),
        throwsA(isA<LockFailure>()),
      );
    },
  );

  test(
    'approval rechecks the vault and serializes against lock changes',
    () async {
      final vault = Box();
      var revoked = 0;
      final store = PrivacyStore(
        vault,
        revokeBackups: () async {
          revoked++;
        },
      );
      final lock = AppLock(store, TestVerifier());
      await lock.open();
      final ready = Completer<void>();
      final done = Completer<void>();
      final enable = lock.ifUnprotected(() async {
        ready.complete();
        await done.future;
      });
      await ready.future;
      await expectLater(
        lock.setSecret(SecretKind.pin, '4567'),
        throwsA(isA<LockFailure>()),
      );
      done.complete();
      await enable;
      vault.raw = '{';
      await expectLater(
        lock.ifUnprotected(() async => fail('corrupt profile approved')),
        throwsA(anything),
      );
      expect(revoked, 1);
      vault.raw = null;
      await lock.setSecret(SecretKind.pin, '4567');
      expect(revoked, 2);
      await AppLock(store, TestVerifier()).open();
      expect(revoked, 3);
    },
  );
}
