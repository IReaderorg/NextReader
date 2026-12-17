import 'dart:convert';

import 'package:nextreader/features/security/domain/app_lock.dart';
import 'package:nextreader/features/security/data/privacy_store.dart';
import 'package:nextreader/platform/domain/secure_vault.dart';

import 'session_case.dart' show check;

class Box implements SecureVault {
  String? raw;
  @override
  Future<String?> read(String key) async => raw;
  @override
  Future<void> replace(String key, String? value) async {
    raw = value;
  }
}

Future<void> main() async {
  final box = Box();
  final store = PrivacyStore(box);
  check(!(await store.load()).protected, 'new account');
  const pin = (kind: SecretKind.pin, verifier: 'verified-salt-and-hash');
  await store.save(
    const PrivacyProfile(
      credential: pin,
      deviceUnlock: true,
      adultLock: true,
      hideCovers: true,
      secureScreen: true,
      delay: LockDelay.five,
    ),
  );
  final read = await PrivacyStore(box).load();
  check(
    read.credential == pin &&
        read.deviceUnlock &&
        read.adultLock &&
        read.hideCovers &&
        read.secureScreen &&
        read.delay == LockDelay.five,
    'restore all fields',
  );
  final saved = jsonDecode(box.raw!) as Map<String, dynamic>;
  final legacy = {...saved}..remove('adultLock');
  box.raw = jsonEncode(legacy);
  check(!(await store.load()).adultLock, 'compatible with pre-lock profiles');
  for (final corrupted in [
    jsonEncode({...saved, 'adultLock': 'false'}),
    jsonEncode({...saved, 'adultLock': null}),
    '{',
    '{}',
    'null',
    jsonEncode({...saved, 'kind': 'broken'}),
    jsonEncode({...saved, 'verifier': null}),
    jsonEncode({...saved, 'timeout': 'impossible'}),
  ]) {
    box.raw = corrupted;
    bool refused = false;
    try {
      await store.load();
    } on FormatException {
      refused = true;
    }
    check(refused, 'corrupt lock record must fail closed');
  }
  await store.save(const PrivacyProfile(hideCovers: true));
  check(
    !(await store.load()).protected && (await store.load()).hideCovers,
    'clear password but retain privacy',
  );
}
