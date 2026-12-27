// Authentication returns a one-use admission step. The foreground UI alone
// may accept it, after checking the attempt survived the window lifecycle.
typedef DesktopAdmission = void Function();
typedef DesktopUnlock = Future<DesktopAdmission?> Function(String secret);

/// Another desktop client owns or protects the selected library.
final class DesktopProfileUnavailable implements Exception {
  const DesktopProfileUnavailable({this.unlock});

  final DesktopUnlock? unlock;
}

abstract interface class SecureVault {
  Future<String?> read(String key);
  Future<void> replace(String key, String? value);
}

/// Keep competing device key writes and one-time imports atomic.
abstract interface class ConditionalVault implements SecureVault {
  Future<bool> replaceIfUnchanged(String key, String? expected, String? value);
}

/// Legacy credentials travel into the engine only once.
abstract interface class ImportingVault {
  Future<void> importLegacy(String key, String value);
}
