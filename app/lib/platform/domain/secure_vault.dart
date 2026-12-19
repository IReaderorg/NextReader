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
