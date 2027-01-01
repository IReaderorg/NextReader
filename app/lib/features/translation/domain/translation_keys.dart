import 'translation_settings.dart';

/// Persists optional per-provider translation API keys in platform secure
/// storage so users can configure keys once in Translation Engine settings
/// instead of re-pasting them on every chapter.
abstract interface class TranslationKeyVault {
  Future<String?> load(TranslationProviderKind provider);
  Future<void> save(TranslationProviderKind provider, String? value);
}

final class _MemoryTranslationKeyVault implements TranslationKeyVault {
  final Map<TranslationProviderKind, String> _keys = {};

  @override
  Future<String?> load(TranslationProviderKind provider) async =>
      _keys[provider];

  @override
  Future<void> save(TranslationProviderKind provider, String? value) async {
    final clean = value?.trim() ?? '';
    if (clean.isEmpty) {
      _keys.remove(provider);
    } else {
      _keys[provider] = clean;
    }
  }
}

/// Active translation key store used across settings editors and approval sheets.
final class TranslationKeys {
  TranslationKeys._();

  static TranslationKeyVault _vault = _MemoryTranslationKeyVault();

  static void register(TranslationKeyVault vault) {
    _vault = vault;
  }

  static Future<String?> load(TranslationProviderKind provider) async {
    if (provider.onDevice ||
        provider == TranslationProviderKind.googleTranslate) {
      return null;
    }
    try {
      final value = (await _vault.load(provider))?.trim();
      return (value == null || value.isEmpty) ? null : value;
    } catch (_) {
      return null;
    }
  }

  static Future<void> save(
    TranslationProviderKind provider,
    String? value,
  ) async {
    if (provider.onDevice ||
        provider == TranslationProviderKind.googleTranslate) {
      return;
    }
    final clean = value?.trim() ?? '';
    try {
      await _vault.save(provider, clean.isEmpty ? null : clean);
    } catch (_) {}
  }

  static void resetForTesting([TranslationKeyVault? vault]) {
    _vault = vault ?? _MemoryTranslationKeyVault();
  }
}
