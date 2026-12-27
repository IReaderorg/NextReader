import 'dart:convert';

enum SecretKind {
  pin,
  password;

  bool accepts(String value) => switch (this) {
    SecretKind.pin => RegExp(r'^[0-9]{4,6}$').hasMatch(value),
    SecretKind.password =>
      value.runes.length >= 4 &&
          value.trim().isNotEmpty &&
          utf8.encode(value).length <= 1024,
  };
}

enum LockDelay {
  immediate(Duration.zero),
  minute(Duration(minutes: 1)),
  five(Duration(minutes: 5)),
  fifteen(Duration(minutes: 15)),
  hour(Duration(hours: 1)),
  never(null);

  const LockDelay(this.time);
  final Duration? time;
}

enum LockOperation {
  validation,
  readVault,
  writeVault,
  createVerifier,
  verify,
  device,
  capture,
}

enum LockIssue {
  busy,
  credentialRequired,
  device,
  changed,
  locked,
  current,
  invalid,
  capture,
  load,
  save,
  verify,
  create,
  wrongCode,
}

final class LockFailure implements Exception {
  const LockFailure(
    this.issue, {
    this.operation = LockOperation.validation,
    this.cause,
  });

  final LockIssue issue;
  final LockOperation operation;
  // Do not display or interpolate the platform failure.
  final Object? cause;

  static Future<T> guard<T>(
    LockOperation operation,
    Future<T> Function() request,
  ) async {
    try {
      return await request();
    } on LockFailure {
      rethrow;
    } catch (error, stack) {
      final issue = switch (operation) {
        LockOperation.readVault => LockIssue.load,
        LockOperation.writeVault => LockIssue.save,
        LockOperation.createVerifier => LockIssue.create,
        LockOperation.verify => LockIssue.verify,
        LockOperation.device => LockIssue.device,
        LockOperation.capture => LockIssue.capture,
        LockOperation.validation => LockIssue.changed,
      };
      Error.throwWithStackTrace(
        LockFailure(issue, operation: operation, cause: error),
        stack,
      );
    }
  }

  @override
  String toString() => 'lock.${operation.name}.${issue.name}';
}

typedef LocalCredential = ({SecretKind kind, String verifier});

final class PrivacyProfile {
  const PrivacyProfile({
    this.credential,
    this.delay = LockDelay.immediate,
    this.deviceUnlock = false,
    this.hideCovers = false,
    this.secureScreen = false,
    this.adultLock = false,
  });
  final LocalCredential? credential;
  final LockDelay delay;
  final bool deviceUnlock;
  final bool hideCovers;
  final bool secureScreen;
  final bool adultLock;
  bool get protected => credential != null;
  PrivacyProfile withCredential(LocalCredential? next) => PrivacyProfile(
    credential: next,
    delay: delay,
    hideCovers: hideCovers,
    secureScreen: secureScreen,
    adultLock: next != null && adultLock,
  );

  PrivacyProfile _changed({
    LockDelay? delay,
    bool? deviceUnlock,
    bool? hideCovers,
    bool? secureScreen,
    bool? adultLock,
  }) => PrivacyProfile(
    credential: credential,
    deviceUnlock: deviceUnlock ?? this.deviceUnlock,
    delay: delay ?? this.delay,
    hideCovers: hideCovers ?? this.hideCovers,
    secureScreen: secureScreen ?? this.secureScreen,
    adultLock: adultLock ?? this.adultLock,
  );
}

abstract interface class PrivacyRepository {
  Future<PrivacyProfile> load();
  Future<void> save(PrivacyProfile profile);
}

abstract interface class LocalVerifier {
  Future<String> create(String secret);
  Future<bool> check(String secret, String verifier);
}

/// Shared retry policy for local credentials, including startup recovery.
final class UnlockAttempts {
  UnlockAttempts({Duration Function()? clock}) : _clock = clock ?? _elapsed();

  static Duration Function() _elapsed() {
    final time = Stopwatch()..start();
    return () => time.elapsed;
  }

  final Duration Function() _clock;
  int _attempts = 0;
  Duration? _retry;
  Duration get retryIn {
    final value = _retry;
    if (value == null) return Duration.zero;
    final remaining = value - _clock();
    return remaining.isNegative ? Duration.zero : remaining;
  }

  void record(bool accepted) {
    if (accepted) {
      _attempts = 0;
      _retry = null;
    } else {
      _attempts++;
      if (_attempts >= 5) {
        _retry = _clock() + Duration(seconds: 5 << (_attempts - 5).clamp(0, 5));
      }
    }
  }
}

/// Require a fresh unlock when storage is unavailable or a new process opens.
/// An authentication started before leaving the app cannot unlock the return.
final class AppLock {
  AppLock(this._repository, this._verifier, {Duration Function()? clock})
    : _clock = clock ?? UnlockAttempts._elapsed();

  final Duration Function() _clock;
  final PrivacyRepository _repository;
  final LocalVerifier _verifier;
  PrivacyProfile? _profile;
  bool get ready => _profile != null;
  PrivacyProfile get profile => _profile!;
  bool _locked = true;
  bool get locked => _locked;
  int _revision = 0;
  bool _busy = false;
  bool _adultOpen = false;
  bool get adultLocked => ready && profile.adultLock && !_adultOpen;
  late final attempts = UnlockAttempts(clock: _clock);
  Duration? _left;
  Duration get retryIn => attempts.retryIn;

  Future<T> _exclusive<T>(Future<T> Function() action) async {
    if (_busy) {
      throw const LockFailure(LockIssue.busy);
    }
    _busy = true;
    try {
      return await action();
    } finally {
      _busy = false;
    }
  }

  Future<void> open() => _exclusive(() async {
    if (ready) return;
    final value = await _repository.load();
    _profile = value;
    _locked = value.protected;
  });

  /// Never approve an unattended export while a credential is present,
  /// being changed, or could not be verified against the device store.
  Future<T> ifUnprotected<T>(Future<T> Function() approve) =>
      _exclusive(() async {
        _requireOpen();
        final revision = _revision;
        if (profile.protected || (await _repository.load()).protected) {
          throw const LockFailure(LockIssue.locked);
        }
        _requireOpen();
        if (_revision != revision) throw const LockFailure(LockIssue.changed);
        return approve();
      });

  void background() {
    if (_left != null) return;
    _left = _clock();
    _adultOpen = false;
    _revision++;
    if (ready && profile.protected && profile.delay == LockDelay.immediate) {
      _locked = true;
    }
  }

  void resume() {
    final left = _left;
    _left = null;
    if (!ready || left == null || !profile.protected) return;
    final delay = profile.delay.time;
    if (delay != null && _clock() - left >= delay) _locked = true;
  }

  void lockNow() {
    if (ready && profile.protected) {
      _locked = true;
      _adultOpen = false;
      _revision++;
    }
  }

  Future<bool> _matches(String? secret) async {
    final credential = _profile?.credential;
    if (credential == null ||
        secret == null ||
        _left != null ||
        retryIn > Duration.zero) {
      return false;
    }
    final revision = _revision;
    final ok =
        credential.kind.accepts(secret) &&
        await LockFailure.guard(
          LockOperation.verify,
          () => _verifier.check(secret, credential.verifier),
        );
    if (!ok) {
      // A failed attempt still counts when focus changes during verification.
      attempts.record(false);
      return false;
    }
    if (_revision != revision || _left != null) return false;
    attempts.record(true);
    return true;
  }

  Future<bool> unlock(String secret) => _exclusive(() async {
    if (!await _matches(secret)) return false;
    _locked = false;
    return true;
  });

  Future<bool> unlockDevice(Future<bool> Function() prompt) =>
      _exclusive(() async {
        if (!ready ||
            !profile.protected ||
            !profile.deviceUnlock ||
            _left != null) {
          return false;
        }
        final revision = _revision;
        if (!await LockFailure.guard(LockOperation.device, prompt) ||
            _revision != revision ||
            _left != null) {
          return false;
        }
        _locked = false;
        attempts.record(true);
        return true;
      });

  Future<void> setDeviceUnlock(
    bool enabled,
    String current,
    Future<bool> Function() prompt,
  ) => _exclusive(() async {
    final revision = _revision;
    await _confirm(current);
    if (!profile.protected) {
      throw const LockFailure(LockIssue.credentialRequired);
    }
    if (enabled && !await LockFailure.guard(LockOperation.device, prompt)) {
      throw const LockFailure(LockIssue.device);
    }
    await _commit(profile._changed(deviceUnlock: enabled), revision);
  });

  Future<void> setAdultLock(bool enabled, String current) =>
      _exclusive(() async {
        final revision = _revision;
        await _confirm(current);
        if (!profile.protected) {
          throw const LockFailure(LockIssue.credentialRequired);
        }
        await _commit(profile._changed(adultLock: enabled), revision);
      });

  Future<void> unlockAdult(String current) => _exclusive(() async {
    final revision = _revision;
    await _confirm(current);
    _requireOpen();
    if (_revision != revision || !profile.adultLock) {
      throw const LockFailure(LockIssue.changed);
    }
    _adultOpen = true;
  });

  void lockAdult() => _adultOpen = false;

  void _requireOpen() {
    if (!ready || locked || _left != null) {
      throw const LockFailure(LockIssue.locked);
    }
  }

  Future<void> _confirm(String? current) async {
    _requireOpen();
    if (profile.protected && !await _matches(current)) {
      throw const LockFailure(LockIssue.current);
    }
  }

  Future<void> _commit(PrivacyProfile next, int revision) async {
    _requireOpen();
    if (_revision != revision) throw const LockFailure(LockIssue.changed);
    await _repository.save(next);
    if (next.credential != profile.credential ||
        next.adultLock != profile.adultLock) {
      _adultOpen = false;
    }
    _profile = next;
    if (revision != _revision && next.protected) _locked = true;
    if (!next.protected) _locked = false;
  }

  Future<void> setSecret(SecretKind kind, String secret, {String? current}) =>
      _exclusive(() async {
        final revision = _revision;
        if (!kind.accepts(secret)) {
          throw const LockFailure(LockIssue.invalid);
        }
        await _confirm(current);
        final verifier = await LockFailure.guard(
          LockOperation.createVerifier,
          () => _verifier.create(secret),
        );
        await _commit(
          profile.withCredential((kind: kind, verifier: verifier)),
          revision,
        );
      });

  Future<void> disable(String current) => _exclusive(() async {
    final revision = _revision;
    await _confirm(current);
    await _commit(profile.withCredential(null), revision);
  });

  Future<void> changePrivacy({
    bool? hideCovers,
    bool? secureScreen,
    LockDelay? delay,
  }) => _exclusive(() async {
    _requireOpen();
    await _commit(
      profile._changed(
        delay: delay,
        hideCovers: hideCovers,
        secureScreen: secureScreen,
      ),
      _revision,
    );
  });
}
