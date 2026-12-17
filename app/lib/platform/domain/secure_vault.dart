abstract interface class SecureVault {
  Future<String?> read(String key);
  Future<void> replace(String key, String? value);
}
