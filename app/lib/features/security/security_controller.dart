import 'package:flutter/widgets.dart';

import 'domain/app_lock.dart';

class SecurityController extends ChangeNotifier {
  SecurityController(
    this.session, {
    required this.protect,
    required this.authenticate,
    required this.supportsDevice,
    this.restrictAdult,
  });
  final AppLock session;
  final void Function(bool)? restrictAdult;
  final Future<bool> Function(bool) protect;
  final Future<bool> Function(String) authenticate;
  final Future<bool> Function() supportsDevice;
  bool ready = false;
  bool _loading = false;
  bool _disposed = false;
  bool failed = false;
  bool screenUnavailable = false;
  bool obscured = false;
  bool busy = false;
  int coverSession = 0;
  PrivacyProfile get profile => session.profile;
  bool get sealed => !ready || session.locked || obscured;
  late final Future<bool> deviceAvailable = _supports();
  Future<bool> _supports() async {
    try {
      return await supportsDevice();
    } catch (_) {
      return false;
    }
  }

  void _emit() {
    if (_disposed) return;
    restrictAdult?.call(!ready || session.adultLocked);
    notifyListeners();
  }

  Future<void> load({bool acceptMissingProtection = false}) async {
    if (ready || _loading) return;
    _loading = true;
    failed = false;
    _emit();
    try {
      await session.open();
      screenUnavailable = profile.secureScreen && !await protect(true);
      if (!screenUnavailable || acceptMissingProtection) ready = true;
    } catch (_) {
      failed = true;
    } finally {
      _loading = false;
      _emit();
    }
  }

  void background() {
    session.background();
    coverSession++;
    obscured = ready && profile.protected;
    _emit();
  }

  void resume() {
    session.resume();
    obscured = false;
    _emit();
  }

  void lockAdult() {
    session.lockAdult();
    _emit();
  }

  void lockNow() {
    session.lockNow();
    coverSession++;
    _emit();
  }

  Future<T> run<T>(Future<T> Function() work) async {
    if (busy) throw const LockFailure('A change is already in progress.');
    busy = true;
    _emit();
    try {
      return await work();
    } finally {
      busy = false;
      _emit();
    }
  }

  Future<void> setScreen(bool enabled) => run(() async {
    final before = profile.secureScreen;
    if (!await protect(enabled)) {
      throw const LockFailure(
        'Screen protection is unavailable on this device.',
      );
    }
    try {
      await session.changePrivacy(secureScreen: enabled);
      screenUnavailable = false;
    } catch (_) {
      await protect(before);
      rethrow;
    }
  });
  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class SecurityScope extends InheritedNotifier<SecurityController> {
  const SecurityScope({
    super.key,
    required SecurityController controller,
    required super.child,
  }) : super(notifier: controller);
  static SecurityController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SecurityScope>()?.notifier;
}

String securityMessage(Object error) => error is LockFailure
    ? error.message
    : 'Cannot save the change. Check device storage and try again.';
