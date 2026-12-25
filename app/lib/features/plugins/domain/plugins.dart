import 'dart:typed_data';

import '../../speech/domain/speech_server.dart';
import '../../translation/domain/translation_settings.dart';

enum PluginKind { theme, tts, translation, timer }

final class PluginInterval {
  const PluginInterval({required this.focusMinutes, required this.restMinutes});
  final int focusMinutes, restMinutes;
}

enum PluginAction { enable, disable, rollback, remove }

enum PluginIssue {
  invalid,
  unsupported,
  mismatch,
  storage,
  network,
  stale,
  conflict,
  limit,
}

final class PluginFailure implements Exception {
  const PluginFailure(this.issue, [this.cause]);
  final PluginIssue issue;
  final Object? cause;
}

final class PluginOffer {
  const PluginOffer({
    required this.id,
    required this.version,
    required this.kind,
    required this.name,
    required this.description,
    required this.author,
    required this.size,
    required this.sha256,
  });
  final String id, name, description, author, sha256;
  final int version, size;
  final PluginKind kind;
}

/// ARGB values validated by the host. The UI supplies the remaining Material
/// roles using the active platform's brightness and typography preferences.
typedef PluginColors = ({
  int primary,
  int onPrimary,
  int primaryContainer,
  int onPrimaryContainer,
  int secondary,
  int onSecondary,
  int secondaryContainer,
  int onSecondaryContainer,
  int tertiary,
  int onTertiary,
  int tertiaryContainer,
  int onTertiaryContainer,
  int error,
  int onError,
  int errorContainer,
  int onErrorContainer,
  int background,
  int onBackground,
  int surface,
  int onSurface,
  int surfaceVariant,
  int onSurfaceVariant,
  int outline,
  int outlineVariant,
  int scrim,
  int inverseSurface,
  int inverseOnSurface,
  int inversePrimary,
});

final class PluginPackage {
  const PluginPackage({
    required this.info,
    required this.enabled,
    required this.selectionKey,
    this.repositoryUrl,
    this.rollbackVersion,
    this.light,
    this.dark,
    this.timer = const [],
    this.speech,
    this.translation,
  });

  final PluginOffer info;
  final bool enabled;
  final String selectionKey;
  final String? repositoryUrl;
  final int? rollbackVersion;
  final PluginColors? light, dark;
  final List<PluginInterval> timer;
  final SpeechServer? speech;
  final TranslationServer? translation;
}

typedef PluginLibrary = ({int revision, List<PluginPackage> installed});

abstract interface class PluginStore {
  Future<PluginLibrary> load();
  Future<List<String>> repositories();
  Future<List<PluginOffer>> catalog(String url);
  Future<Uint8List?> pick();
  Future<PluginPackage> inspect(Uint8List bytes);
  Future<PluginLibrary> importFile(
    Uint8List bytes,
    String sha256,
    int revision,
  );
  Future<PluginLibrary> install(String url, PluginOffer offer, int revision);
  Future<PluginLibrary> upgrade(String url, List<String> digests, int revision);
  Future<PluginLibrary> change(String id, PluginAction action, int revision);
}
