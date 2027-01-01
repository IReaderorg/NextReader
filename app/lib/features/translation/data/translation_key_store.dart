import 'package:flutter/foundation.dart' show kIsWeb;

import '../../../platform/domain/secure_vault.dart';
import '../../../platform/secure_vault.dart';
import '../domain/translation_keys.dart';
import '../domain/translation_settings.dart';

/// Securely stores per-provider translation API keys in the OS vault
/// (Android Keystore / Windows DPAPI / macOS Keychain) with an in-memory cache.
final class PlatformTranslationKeyStore implements TranslationKeyVault {
  PlatformTranslationKeyStore({this.vault});

  static const _namespace = 'omnira_translation_keys';
  final SecureVault? vault;
  SecureVault? _resolved;
  final Map<TranslationProviderKind, String?> _cache = {};

  SecureVault? get _store {
    if (vault != null) return vault;
    if (kIsWeb) return null;
    return _resolved ??= PlatformVault(_namespace);
  }

  String _storageKey(TranslationProviderKind provider) =>
      'api_key.${provider.name}';

  @override
  Future<String?> load(TranslationProviderKind provider) async {
    if (_cache.containsKey(provider)) return _cache[provider];
    final store = _store;
    if (store == null) return null;
    try {
      final raw = (await store.read(_storageKey(provider)))?.trim();
      final normalized = (raw == null || raw.isEmpty) ? null : raw;
      _cache[provider] = normalized;
      return normalized;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(TranslationProviderKind provider, String? value) async {
    final clean = value?.trim() ?? '';
    final normalized = clean.isEmpty ? null : clean;
    _cache[provider] = normalized;
    final store = _store;
    if (store == null) return;
    try {
      await store.replace(_storageKey(provider), normalized);
    } catch (_) {}
  }
}
