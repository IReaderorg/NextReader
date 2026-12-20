enum ScreenWakeSupport { available, insecure, unsupported }

final class ScreenWakeFailure implements Exception {
  const ScreenWakeFailure(this.operation, this.cause);
  final String operation;
  final Object cause;
}

/// A browser sentinel belongs to a single screen request, even if a newer
/// request is granted before an older permission prompt returns.
abstract interface class ScreenWakeHandle {
  bool get released;
  set onRelease(void Function()? listener);
  Future<void> release();
}

final class BrowserWakeLock {
  BrowserWakeLock({
    required this.isSecure,
    required this.isSupported,
    required this.isVisible,
    required this.request,
  });

  final bool Function() isSecure, isSupported, isVisible;
  final Future<ScreenWakeHandle> Function() request;
  ScreenWakeHandle? _held;
  int _revision = 0;

  ScreenWakeSupport get support {
    if (!isSecure()) return ScreenWakeSupport.insecure;
    return isSupported()
        ? ScreenWakeSupport.available
        : ScreenWakeSupport.unsupported;
  }

  Future<void> _release(ScreenWakeHandle lock) async {
    try {
      lock.onRelease = null;
      if (!lock.released) await lock.release();
    } catch (error, stack) {
      Error.throwWithStackTrace(ScreenWakeFailure('release', error), stack);
    }
  }

  Future<bool> update(bool enabled, {void Function()? onReleased}) async {
    final revision = ++_revision;
    final old = _held;
    _held = null;
    if (old != null) await _release(old);
    if (!enabled) return true;
    if (revision != _revision ||
        support != ScreenWakeSupport.available ||
        !isVisible()) {
      return false;
    }

    final ScreenWakeHandle lock;
    try {
      lock = await request();
    } catch (error, stack) {
      Error.throwWithStackTrace(ScreenWakeFailure('request', error), stack);
    }
    if (revision != _revision || !isVisible() || lock.released) {
      await _release(lock);
      return false;
    }
    _held = lock;
    lock.onRelease = () {
      if (revision != _revision || !identical(_held, lock)) return;
      _held = null;
      lock.onRelease = null;
      // Switching tabs is a normal release. Flutter's foreground lifecycle
      // will request a new handle when this reader becomes visible again.
      if (isVisible()) onReleased?.call();
    };
    return true;
  }
}
