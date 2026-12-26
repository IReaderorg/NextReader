import 'dart:convert';
import 'dart:typed_data';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/picked_file.dart'
    show
        DocumentSaver,
        pickPluginInputStream,
        pickPluginStream,
        pickReaderBackdropStream,
        pickSubtitleStream;
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../../../shared/data/bounded_bytes.dart';
import '../../reader/domain/reader_backdrop.dart';
import '../../sources/data/repositories/preferences.dart';
import '../../speech/data/speech_bridge.dart' show decodeSpeechServer;
import '../../translation/domain/translation_settings.dart';
import '../domain/plugins.dart';

final class EnginePluginStore implements ReviewedPluginStore, PluginToolStore {
  EnginePluginStore({this.directory});
  final String? directory;

  Future<T> _run<T>(
    Future<T> Function(String) call, {
    bool tool = false,
  }) async {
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
      if (tool) {
        final safe = switch (issue) {
          PluginIssue.limit => PluginIssue.inputLimit,
          PluginIssue.invalid ||
          PluginIssue.network ||
          PluginIssue.storage => PluginIssue.toolFailed,
          _ => issue,
        };
        Error.throwWithStackTrace(PluginFailure(safe), stack);
      }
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
    (dir) async => List.unmodifiable(
      (await api.pluginCatalogForProfile(
        dir: dir,
        consent: true,
        url: url,
      )).map(_offer),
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
  Future<PluginInstallReview> previewInstall(
    String url,
    PluginOffer offer,
    int revision, {
    required bool Function() approved,
  }) => _run((dir) async {
    if (!approved()) throw const PluginFailure(PluginIssue.stale);
    final review = await api.pluginPreviewInstall(
      dir: dir,
      url: url,
      id: offer.id,
      sha256: offer.sha256,
      revision: revision,
      consent: true,
    );
    final packages = List<PluginInstallEntry>.unmodifiable(
      review.packages.map(_entry),
    );
    final root = packages
        .where((entry) => entry.offer.id == offer.id)
        .singleOrNull;
    if (review.revision != revision ||
        review.rootId != offer.id ||
        review.token.isEmpty ||
        root == null ||
        root.offer.sha256 != offer.sha256 ||
        root.offer.version != offer.version ||
        !root.offer.sameKind(offer)) {
      throw const PluginFailure(PluginIssue.mismatch);
    }
    return (
      revision: review.revision,
      rootId: review.rootId,
      packages: packages,
      apply: (bool Function() approved) async {
        if (!approved()) throw const PluginFailure(PluginIssue.stale);
        return _run((current) async {
          if (current != dir || !approved()) {
            throw const PluginFailure(PluginIssue.stale);
          }
          return _library(
            await api.pluginInstallReviewed(
              dir: current,
              url: url,
              id: offer.id,
              sha256: offer.sha256,
              revision: revision,
              consent: true,
              token: review.token,
            ),
          );
        });
      },
    );
  });

  @override
  Future<PluginToolInfo> toolInfo(PluginOffer offer, int revision) =>
      _run((dir) async {
        final info = await api.pluginToolInfo(
          dir: dir,
          id: offer.id,
          revision: revision,
        );
        if (info.id != offer.id ||
            info.sha256 != offer.sha256 ||
            info.kind != offer.toolKind ||
            info.limit < 0 ||
            (info.fileInput && info.imageInput)) {
          throw const PluginFailure(PluginIssue.mismatch);
        }
        return (
          id: info.id,
          kind: info.kind,
          sha256: info.sha256,
          revision: revision,
          origin: info.origin,
          sourceId: info.sourceId,
          fileInput: info.fileInput,
          imageInput: info.imageInput,
          suggestedExtension: info.suggestedExtension,
          limit: info.limit,
        );
      }, tool: true);

  @override
  Future<Uint8List?> pickInput(PluginToolInfo info) => _run((_) async {
    if (!info.fileInput && !info.imageInput) {
      throw const PluginFailure(PluginIssue.unsupported);
    }
    try {
      final stream = await (info.imageInput
          ? pickReaderBackdropStream(artwork: true)
          : info.kind == 'subtitles'
          ? pickSubtitleStream()
          : pickPluginInputStream());
      if (stream == null) return null;
      return await readBoundedBytes(
        stream,
        maxBytes: info.limit,
        overflow: const PluginFailure(PluginIssue.inputLimit),
      );
    } on BackdropFailure catch (error) {
      throw PluginFailure(
        error.issue == BackdropIssue.tooLarge
            ? PluginIssue.inputLimit
            : PluginIssue.toolFailed,
      );
    }
  }, tool: true);

  @override
  Future<PluginToolResult> runTool(
    PluginToolInfo info, {
    required String text,
    required Uint8List bytes,
    required String? approvedOrigin,
    required bool consent,
    required bool Function() approved,
  }) => _run((dir) async {
    if (!consent || approvedOrigin != info.origin || !approved()) {
      throw const PluginFailure(PluginIssue.consent);
    }
    if (bytes.length > info.limit || text.length > info.limit) {
      throw const PluginFailure(PluginIssue.inputLimit);
    }
    final result = await api.pluginRunTool(
      dir: dir,
      id: info.id,
      revision: info.revision,
      sha256: info.sha256,
      text: text,
      bytes: bytes,
      approvedOrigin: approvedOrigin,
      consent: consent,
    );
    return (text: result.text, filename: result.filename);
  }, tool: true);

  @override
  Future<bool> saveResult(
    PluginToolResult result, {
    required bool Function() approved,
  }) => _run((_) {
    if (!approved()) throw const PluginFailure(PluginIssue.consent);
    final name = result.filename;
    if (name == null || name.isEmpty) {
      throw const PluginFailure(PluginIssue.unsupported);
    }
    return const DocumentSaver().pluginResult(name, utf8.encode(result.text));
  }, tool: true);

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

PluginInstallEntry _entry(wire.PluginInstallEntry value) => (
  offer: _offer(value.offer),
  action: switch (value.action) {
    'install' => PluginInstallAction.install,
    'upgrade' => PluginInstallAction.upgrade,
    'reuse' => PluginInstallAction.reuse,
    _ => throw const PluginFailure(PluginIssue.unsupported),
  },
  priorVersion: value.priorVersion,
  origin: value.origin,
  dependencies: List<PluginDependency>.unmodifiable(
    value.dependencies.map(
      (item) => (
        id: item.id,
        minVersion: item.minVersion,
        maxVersion: item.maxVersion,
        sha256: item.sha256,
      ),
    ),
  ),
);

const _tools = {
  'source',
  'dictionary',
  'tracking',
  'metadata',
  'subtitles',
  'textProcessing',
  'imports',
  'exports',
  'cloud',
  'recommendations',
  'ocr',
  'imageTranslation',
  'ai',
};

PluginOffer _offer(wire.PluginOffer value) => PluginOffer(
  id: value.id,
  name: value.name,
  author: value.author,
  description: value.description,
  version: value.version,
  kind: _tools.contains(value.kind)
      ? PluginKind.tool
      : switch (value.kind) {
          'theme' => PluginKind.theme,
          'tts' => PluginKind.tts,
          'translation' => PluginKind.translation,
          'timer' => PluginKind.timer,
          _ => throw const PluginFailure(PluginIssue.unsupported),
        },
  toolKind: _tools.contains(value.kind) ? value.kind : null,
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
    timer: value.timer.isEmpty
        ? const []
        : List<PluginInterval>.unmodifiable(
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
