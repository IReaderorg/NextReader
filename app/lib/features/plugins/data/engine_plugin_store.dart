import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/picked_file.dart' show pickPluginStream;
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../../../shared/data/bounded_bytes.dart';
import '../../sources/data/repositories/preferences.dart';
import '../../speech/data/speech_bridge.dart' show decodeSpeechServer;
import '../../translation/domain/translation_settings.dart';
import '../domain/plugins.dart';

final class EnginePluginStore implements PluginStore {
  EnginePluginStore({this.directory});
  final String? directory;

  Future<T> _run<T>(Future<T> Function(String) call) async {
    try {
      await ensureEngine();
      return await call(directory ?? await wasmSourcesDirectory());
    } on PluginFailure {
      rethrow;
    } catch (error, stack) {
      final code = error.toString();
      final issue = PluginIssue.values.firstWhere(
        (issue) => code == 'plugin.${issue.name}',
        orElse: () => PluginIssue.storage,
      );
      Error.throwWithStackTrace(PluginFailure(issue, error), stack);
    }
  }

  @override
  Future<PluginLibrary> load() =>
      _run((dir) async => _library(await api.pluginList(dir: dir)));

  @override
  Future<List<String>> repositories() => _run(
    (_) async => [
      for (final pin in await const RepositoryPreferences().load())
        if (pin.enabled && !pin.url.hasQuery) pin.url.toString(),
    ],
  );

  @override
  Future<List<PluginOffer>> catalog(String url) => _run(
    (_) async => List.unmodifiable(
      (await api.pluginCatalog(consent: true, url: url)).map(_offer),
    ),
  );

  @override
  Future<Uint8List?> pick() => _run((_) async {
    final stream = await pickPluginStream();
    if (stream == null) return null;
    return readBoundedBytes(
      stream,
      maxBytes: 32 * 1024,
      overflow: const PluginFailure(PluginIssue.limit),
    );
  });

  @override
  Future<PluginPackage> inspect(Uint8List bytes) =>
      _run((_) async => _package(await api.pluginInspect(bytes: bytes)));

  @override
  Future<PluginLibrary> importFile(
    Uint8List bytes,
    String sha256,
    int revision,
  ) => _run(
    (dir) async => _library(
      await api.pluginImport(
        consent: true,
        dir: dir,
        bytes: bytes,
        sha256: sha256,
        revision: revision,
      ),
    ),
  );

  @override
  Future<PluginLibrary> install(String url, PluginOffer offer, int revision) =>
      _run(
        (dir) async => _library(
          await api.pluginInstall(
            consent: true,
            dir: dir,
            url: url,
            id: offer.id,
            sha256: offer.sha256,
            revision: revision,
          ),
        ),
      );

  @override
  Future<PluginLibrary> upgrade(
    String url,
    List<String> digests,
    int revision,
  ) => _run(
    (dir) async => _library(
      await api.pluginUpgrade(
        consent: true,
        dir: dir,
        url: url,
        digests: digests,
        revision: revision,
      ),
    ),
  );

  @override
  Future<PluginLibrary> change(String id, PluginAction action, int revision) =>
      _run(
        (dir) async => _library(
          await api.pluginChange(
            consent: true,
            dir: dir,
            id: id,
            action: action.name,
            revision: revision,
          ),
        ),
      );
}

PluginLibrary _library(wire.PluginLibrary value) => (
  installed: List<PluginPackage>.unmodifiable(value.installed.map(_package)),
  revision: value.revision,
);

PluginOffer _offer(wire.PluginOffer value) => PluginOffer(
  id: value.id,
  name: value.name,
  author: value.author,
  description: value.description,
  version: value.version,
  kind: PluginKind.values.byName(value.kind),
  size: value.size,
  sha256: value.sha256,
);

PluginPackage _package(wire.PluginItem value) {
  final speech = value.speech;
  final translation = value.translation;
  return PluginPackage(
    info: _offer(value.info),
    selectionKey: value.selectionKey,
    enabled: value.enabled,
    rollbackVersion: value.rollbackVersion,
    repositoryUrl: value.repositoryUrl,
    light: _colors(value.light),
    dark: _colors(value.dark),
    timer: List<PluginInterval>.unmodifiable(
      value.timer.map(
        (step) => PluginInterval(
          focusMinutes: step.focusMinutes,
          restMinutes: step.restMinutes,
        ),
      ),
    ),
    speech: speech == null ? null : decodeSpeechServer(speech),
    translation: translation == null
        ? null
        : TranslationServer(
            translation.endpoint,
            provider: TranslationProviderKind.values.byName(
              translation.provider,
            ),
            model: translation.model,
          ),
  );
}

PluginColors? _colors(wire.PluginColors? value) => value == null
    ? null
    : (
        primary: value.primary,
        onPrimary: value.onPrimary,
        primaryContainer: value.primaryContainer,
        onPrimaryContainer: value.onPrimaryContainer,
        secondary: value.secondary,
        onSecondary: value.onSecondary,
        secondaryContainer: value.secondaryContainer,
        onSecondaryContainer: value.onSecondaryContainer,
        tertiary: value.tertiary,
        onTertiary: value.onTertiary,
        tertiaryContainer: value.tertiaryContainer,
        onTertiaryContainer: value.onTertiaryContainer,
        error: value.error,
        onError: value.onError,
        errorContainer: value.errorContainer,
        onErrorContainer: value.onErrorContainer,
        background: value.background,
        onBackground: value.onBackground,
        surface: value.surface,
        onSurface: value.onSurface,
        surfaceVariant: value.surfaceVariant,
        onSurfaceVariant: value.onSurfaceVariant,
        outline: value.outline,
        outlineVariant: value.outlineVariant,
        scrim: value.scrim,
        inverseSurface: value.inverseSurface,
        inverseOnSurface: value.inverseOnSurface,
        inversePrimary: value.inversePrimary,
      );
