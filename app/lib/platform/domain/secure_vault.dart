abstract interface class SecureVault {
  Future<String?> read(String key);
  Future<void> replace(String key, String? value);
}

/// Commit a refresh only if the original account is still signed in.
abstract interface class ConditionalVault implements SecureVault {
  Future<bool> replaceIfUnchanged(String key, String? expected, String? value);
}

abstract interface class ImportingVault implements ConditionalVault {
  Future<void> importLegacy(String key, String value);
}
