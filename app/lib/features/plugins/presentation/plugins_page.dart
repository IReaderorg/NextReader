import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../downloads/download_services.dart' show DownloadScope;
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart' show SourceRegistry;
import '../domain/plugins.dart';
import '../plugin_scope.dart';

part 'plugin_details.dart';
part 'plugin_repository.dart';
part 'plugin_review.dart';
part 'plugin_tool.dart';

Future<void> showPlugins(BuildContext context, PluginController controller) =>
    Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => PluginsPage(controller: controller)),
    );

Future<void> showPluginRepository(
  BuildContext context,
  PluginController controller, {
  String? source,
}) async {
  if (controller.library == null) await controller.restore();
  if (!context.mounted || SecurityScope.maybeOf(context)?.sealed == true) {
    return;
  }
  if (controller.library == null) {
    notify(context, context.l10n.pluginStorage);
    return;
  }
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => _RepositoryPage(controller: controller, source: source),
    ),
  );
}

class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key, required this.controller});
  final PluginController controller;

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  PluginController get controller => widget.controller;
  bool _busy = false;
  PluginIssue? _error;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      controller.accept(await controller.store.load());
    } on PluginFailure catch (error) {
      _error = error.issue;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(Future<void> Function(int) operation) async {
    final library = controller.library;
    if (_busy || library == null) return;
    setState(() => _busy = true);
    try {
      await operation(library.revision);
    } on PluginFailure catch (error) {
      if (error.issue == PluginIssue.stale) await controller.restore();
      if (mounted && !_sealed) {
        notify(context, error.issue.message(context.l10n));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _sealed => SecurityScope.maybeOf(context)?.sealed == true;

  Future<void> _pick() => _edit((revision) async {
    final bytes = await controller.store.pick();
    if (bytes == null || !mounted || _sealed) return;
    final item = await controller.store.inspect(bytes);
    if (!mounted || _sealed) return;
    await _review(
      context,
      controller,
      item.info,
      revision,
      bytes: bytes,
      preview: item,
    );
  });

  Future<void> _browse([String? source]) async {
    await showPluginRepository(context, controller, source: source);
    if (mounted) setState(() {});
  }

  Future<void> _change(PluginPackage item, PluginAction action) =>
      _edit((revision) async {
        final s = context.l10n;
        if (action == PluginAction.remove || action == PluginAction.rollback) {
          final remove = action == PluginAction.remove;
          final title = remove
              ? s.pluginRemove(item.info.name)
              : item.rollbackVersion == 0
              ? s.pluginGroupRollback
              : s.pluginRollback(item.rollbackVersion.toString());
          final ok = await confirmReaderAction(
            context,
            title,
            remove
                ? s.pluginRemoveHint
                : [
                    if (item.rollbackVersion != 0)
                      s.pluginRollbackHint(item.info.name),
                    s.pluginGroupHint,
                  ].join('\n\n'),
            action: remove ? s.uninstall : title,
          );
          if (!ok || !mounted || _sealed) return;
        }
        controller.accept(
          await controller.store.change(item.info.id, action, revision),
        );
      });

  Future<void> _details(PluginPackage item) async {
    final revision = controller.library?.revision;
    final configure = PluginScope.maybeOf(context)?.configure;
    final tool = item.info.kind == PluginKind.tool;
    final store = controller.store;
    final command = await sheet<_Command>(
      context,
      _Details(
        plugin: item,
        canConfigure: item.enabled && !tool && configure != null,
        canRun: item.enabled && tool && store is PluginToolStore,
      ),
    );
    if (command == null || !mounted || _sealed) return;
    if (revision != controller.library?.revision) {
      notify(context, context.l10n.pluginStale);
      return;
    }
    switch (command) {
      case _Command.run:
        if (revision == null || !item.enabled || store is! PluginToolStore) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => _ToolPage(
              controller: controller,
              store: store,
              plugin: item,
              revision: revision,
            ),
          ),
        );
        if (mounted) setState(() {});
      case _Command.configure:
        await configure?.call(context, item.info.kind);
      case _Command.check:
        await _browse(item.repositoryUrl);
      case _Command.rollback:
        await _change(item, PluginAction.rollback);
      case _Command.remove:
        await _change(item, PluginAction.remove);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final items = controller.library?.installed;
    final enabled = !_busy && items != null && _error == null;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.pluginTitle),
        actions: [
          IconButton(
            tooltip: s.refresh,
            onPressed: _busy ? null : _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: _error != null
                ? EmptyPanel(
                    title: s.pluginTitle,
                    message: _error!.message(s),
                    icon: Icons.extension_off_outlined,
                    action: FilledButton(
                      onPressed: _refresh,
                      child: Text(s.retry),
                    ),
                  )
                : items == null
                ? const Center(child: CircularProgressIndicator())
                : Column(
                    children: [
                      if (_busy && ModalRoute.isCurrentOf(context) == true)
                        const LinearProgressIndicator(),
                      Expanded(
                        child: ListView.builder(
                          padding: Space.sheet,
                          itemCount: items.length + 2,
                          itemBuilder: (context, index) {
                            if (index == 0) {
                              return SettingsGroup(
                                children: [
                                  ActionTile(
                                    icon: Icons.travel_explore_outlined,
                                    title: s.pluginBrowse,
                                    onTap: enabled ? () => _browse() : null,
                                  ),
                                  ActionTile(
                                    icon: Icons.file_open_outlined,
                                    title: s.pluginFile,
                                    onTap: enabled ? _pick : null,
                                  ),
                                ],
                              );
                            }
                            if (index == 1) {
                              if (items.isEmpty) {
                                return EmptyPanel(
                                  title: s.pluginEmpty,
                                  message: s.pluginEmptyHint,
                                  icon: Icons.extension_outlined,
                                );
                              }
                              return SectionHeader(s.pluginPresets);
                            }
                            final item = items[index - 2];
                            return Padding(
                              key: ValueKey(item.info.id),
                              padding: const EdgeInsets.only(bottom: Space.sm),
                              child: SettingsGroup(
                                children: [
                                  ListTile(
                                    leading: Icon(item.info.kind.icon),
                                    title: Text(item.info.name),
                                    subtitle: Text(item.info.subtitle(s)),
                                    onTap: enabled
                                        ? () => _details(item)
                                        : null,
                                    trailing: Semantics(
                                      label: item.enabled
                                          ? s.disable
                                          : s.enable,
                                      child: Switch(
                                        value: item.enabled,
                                        onChanged: !enabled
                                            ? null
                                            : (value) => _change(
                                                item,
                                                value
                                                    ? PluginAction.enable
                                                    : PluginAction.disable,
                                              ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

extension _IssueText on PluginIssue {
  String message(AppStrings s) => switch (this) {
    PluginIssue.invalid => s.pluginInvalid,
    PluginIssue.unsupported => s.pluginUnsupported,
    PluginIssue.storage => s.pluginStorage,
    PluginIssue.network => s.pluginNetwork,
    PluginIssue.limit => s.pluginLimit,
    PluginIssue.noMatch => s.pluginNoMatch,
    PluginIssue.disabledDependency => s.pluginEnableFirst,
    PluginIssue.consent => s.pluginConsentDenied,
    PluginIssue.inputLimit => s.pluginTooLarge,
    PluginIssue.individualRequired => s.pluginIndividual,
    PluginIssue.toolFailed => s.pluginToolFailed,
    PluginIssue.mismatch => s.pluginMismatch,
    PluginIssue.conflict => s.pluginConflict,
    PluginIssue.stale => s.pluginStale,
  };
}

extension _KindLabels on PluginKind {
  String label(AppStrings s) => switch (this) {
    PluginKind.timer => s.readingBreakTitle,
    PluginKind.theme => s.theme,
    PluginKind.tts => s.textToSpeech,
    PluginKind.translation => s.translation,
    PluginKind.tool => s.pluginTool,
  };
  String hint(AppStrings s) => switch (this) {
    PluginKind.timer => s.pluginTimerHint,
    PluginKind.theme => s.pluginThemeHint,
    PluginKind.tts => s.pluginSpeechHint,
    PluginKind.translation => s.pluginTranslationHint,
    PluginKind.tool => s.pluginToolHint,
  };
  IconData get icon => switch (this) {
    PluginKind.timer => Icons.timer_outlined,
    PluginKind.theme => Icons.palette_outlined,
    PluginKind.tts => Icons.graphic_eq_rounded,
    PluginKind.translation => Icons.translate_rounded,
    PluginKind.tool => Icons.handyman_outlined,
  };
}

extension _OfferText on PluginOffer {
  String type(AppStrings s) => switch (toolKind) {
    'source' => s.source,
    'dictionary' => s.pluginDictionary,
    'tracking' => s.tracking,
    'metadata' => s.pluginMetadata,
    'subtitles' => s.videoCaptions,
    'textProcessing' => s.pluginTextProcessing,
    'imports' => s.importAction,
    'exports' => s.exportAction,
    'cloud' => s.cloudSync,
    'recommendations' => s.pluginRecommendations,
    'ocr' => s.pluginOcr,
    'imageTranslation' => s.pluginImageTranslation,
    'ai' => s.pluginAi,
    _ => kind.label(s),
  };

  String subtitle(AppStrings s) =>
      s.communityPluginDetails(version.toString(), author, type(s));
}
