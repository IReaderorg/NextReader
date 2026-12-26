import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../device_translation.dart';
import '../domain/reading_rules.dart';
import '../domain/translation_settings.dart';
import 'editors.dart';

/// Mounted by the reader's General tab. Changing a server or a language
/// only edits local preferences. Translation has its own approval sheet.
class ReaderTranslationControls extends StatefulWidget {
  const ReaderTranslationControls({
    super.key,
    required this.repository,
    required this.changes,
  });

  final TranslationRepository repository;
  final Listenable changes;

  @override
  State<ReaderTranslationControls> createState() =>
      _ReaderTranslationControlsState();
}

class _ReaderTranslationControlsState extends State<ReaderTranslationControls> {
  late Future<TranslationSettings> _data;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_reload);
    _data = widget.repository.load();
  }

  @override
  void didUpdateWidget(ReaderTranslationControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.changes != oldWidget.changes ||
        widget.repository != oldWidget.repository) {
      oldWidget.changes.removeListener(_reload);
      widget.changes.addListener(_reload);
      _data = widget.repository.load();
    }
  }

  @override
  void dispose() {
    widget.changes.removeListener(_reload);
    super.dispose();
  }

  void _reload() {
    setState(() {
      _data = widget.repository.load();
    });
  }

  String _failure(AppStrings s, Object error) => switch (error) {
    RuleFailure(issue: RuleIssue.invalid) => s.readingRuleServerInvalid,
    RuleFailure(issue: final issue) => issue.message(s),
    _ => s.readingRuleStorage,
  };

  Future<void> _change(
    TranslationSettings data, {
    TranslationProviderKind? provider,
    bool origin = false,
    String? language,
  }) async {
    if (_busy) return;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final before = _data;
    bool current() =>
        mounted &&
        identical(_data, before) &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!current()) return;
    final server = data.server;
    final selected =
        provider ?? server?.provider ?? TranslationProviderKind.googleTranslate;
    final oldLanguage = origin ? server?.source : server?.target;
    if (language != null && language == oldLanguage) return;
    setState(() => _busy = true);
    var refresh = false;
    try {
      Future<void> saveLanguage(String code) async {
        if (!current() || server == null) {
          throw const RuleFailure(RuleIssue.stale);
        }
        // The Helsinki path embeds both languages. Gemini's path embeds
        // the model. Let the engine rebuild these from the approved origin.
        final rebuild =
            server.provider == TranslationProviderKind.huggingFace ||
            server.provider.fixed;
        try {
          await widget.repository.setServer(
            TranslationServer(
              rebuild ? server.origin : server.endpoint,
              provider: server.provider,
              model: server.model,
              prompt: server.prompt,
              tuning: server.tuning,
              source: origin ? code : server.source,
              target: origin ? server.target : code,
            ),
          );
          refresh = true;
        } on RuleFailure catch (error) {
          if (error.issue == RuleIssue.stale) refresh = true;
          rethrow;
        }
      }

      var code = language;
      if (code == _custom) {
        final s = context.l10n;
        final result = await showInputPrompt(
          context,
          title: origin ? s.readerTranslationOrigin : s.readerTranslationTarget,
          hint: _pairOnly(selected)
              ? s.devicePairHint
              : origin
              ? s.readingRuleFromHint
              : s.readingRuleToHint,
          fields: [
            PromptField(
              'reader-language-code',
              s.languageCode,
              initial: oldLanguage ?? '',
            ),
          ],
          action: server == null ? s.next : s.save,
          submit: server == null
              ? null
              : (values) => saveLanguage(values.single),
          errorText: _failure,
        );
        if (result == null || server != null || !current()) return;
        code = result.single;
      }
      if (server != null && code != null) {
        await saveLanguage(code);
      } else {
        // Preset the same editor as the translation suite. It supplies the
        // provider's saved model, handles endpoint changes and drops prompts
        // from a different provider. Dismissing it never writes a draft.
        if (!mounted) return;
        refresh =
            await configureServer(
              context,
              widget.repository,
              server,
              savedModels: data.savedModels,
              choice: (
                provider: selected,
                source: origin && code != null
                    ? code
                    : server?.source ?? 'auto',
                target: !origin && code != null ? code : server?.target ?? 'en',
                current: current,
              ),
            ) ==
            true;
      }
    } catch (error) {
      if (mounted && current()) notify(context, _failure(context.l10n, error));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          // Real writes notify synchronously. Alternate stores can rely on
          // this fallback without making the engine read a second time.
          if (refresh && identical(_data, before)) {
            _data = widget.repository.load();
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<TranslationSettings>(
    future: _data,
    builder: (context, result) {
      final s = context.l10n;
      final data = result.data;
      if (result.hasError) {
        return ListTile(
          title: Text(s.readingRuleLoadFailed),
          trailing: IconButton(
            tooltip: s.retry,
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _reload,
          ),
        );
      }
      if (data == null) {
        return Semantics(
          label: s.loading,
          child: const SizedBox(
            height: Space.target,
            child: Center(child: LinearProgressIndicator()),
          ),
        );
      }
      final enabled =
          !_busy &&
          result.connectionState == ConnectionState.done &&
          SecurityScope.maybeOf(context)?.sealed != true;
      final server = data.server;
      final provider = server?.provider;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ReaderChoice<TranslationProviderKind>(
            title: s.suiteModel,
            id: 'provider',
            selection: provider,
            label: provider?.localizedLabel(s) ?? s.select,
            choices: () => [
              for (final kind in TranslationProviderKind.values)
                PopupMenuItem(
                  value: kind,
                  enabled: !kind.onDevice || DeviceTranslation.supported,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(kind.localizedLabel(s)),
                      if (kind.onDevice && !DeviceTranslation.supported)
                        Text(
                          s.deviceUnsupported,
                          style: Theme.of(context).textTheme.bodySmall,
                        )
                      else if (data.savedModels[kind] case final saved?)
                        Text(
                          saved.model,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
            ],
            onSelect: enabled
                ? (choice) => _change(data, provider: choice)
                : null,
          ),
          _EngineStatus(
            server: server,
            onTap: enabled ? () => _change(data, provider: provider) : null,
          ),
          ReaderTranslationLanguages(
            server: server,
            onSelect: enabled
                ? (origin, tag) => _change(data, origin: origin, language: tag)
                : null,
          ),
        ],
      );
    },
  );

}

const _custom = '';
bool _pairOnly(TranslationProviderKind? kind) =>
    kind?.onDevice == true || kind == TranslationProviderKind.huggingFace;

class ReaderTranslationLanguages extends StatelessWidget {
  const ReaderTranslationLanguages({
    super.key,
    required this.server,
    required this.onSelect,
  });

  final TranslationServer? server;
  final void Function(bool origin, String tag)? onSelect;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final origin in [true, false]) _language(context.l10n, origin),
    ],
  );

  Widget _language(AppStrings s, bool origin) {
    final selected = origin ? server?.source : server?.target;
    final other = origin ? server?.target : server?.source;
    final pair = _pairOnly(server?.provider);
    String label(String tag) {
      if (tag == 'auto') return s.autoDetect;
      if (tag == 'zh') return s.readerTranslationChinese;
      final locale = AppStrings.localeFor(tag);
      if (locale == null) return tag;
      final name = s.languageName(tag);
      return locale.toLanguageTag().toLowerCase() == tag.toLowerCase()
          ? name
          : s.communityPair(name, tag);
    }

    return _ReaderChoice<String>(
      id: origin ? 'origin' : 'target',
      title: origin ? s.readerTranslationOrigin : s.readerTranslationTarget,
      selection: selected,
      label: selected == null ? s.select : label(selected),
      choices: () {
        final tags = <String>{
          if (origin && !pair) 'auto',
          for (final locale in AppStrings.supportedLocales)
            if (!pair || locale.languageCode.length == 2)
              pair ? locale.languageCode : locale.toLanguageTag().toLowerCase(),
          ?selected,
        };
        return [
          PopupMenuItem(value: _custom, child: Text(s.readerTranslationCustom)),
          for (final tag in tags)
            PopupMenuItem(
              value: tag,
              enabled: tag != other,
              child: Text(label(tag)),
            ),
        ];
      },
      onSelect: onSelect == null ? null : (tag) => onSelect!(origin, tag),
    );
  }
}

class _ReaderChoice<T> extends StatelessWidget {
  const _ReaderChoice({
    required this.id,
    required this.title,
    required this.selection,
    required this.label,
    required this.choices,
    required this.onSelect,
  });

  final String id;
  final String title;
  final T? selection;
  final String label;
  final List<PopupMenuEntry<T>> Function() choices;
  final ValueChanged<T>? onSelect;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Row(
        children: [
          Expanded(child: Text(title, style: theme.textTheme.titleMedium)),
          const SizedBox(width: Space.sm),
          Flexible(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Material(
                color: theme.colorScheme.surfaceContainerHigh,
                borderRadius: Space.pill,
                clipBehavior: Clip.antiAlias,
                child: PopupMenuButton<T>(
                  key: ValueKey('reader-translation-$id'),
                  tooltip: title,
                  enabled: onSelect != null,
                  initialValue: selection,
                  itemBuilder: (_) => choices(),
                  onSelected: onSelect,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: Space.target),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: Space.md,
                        end: Space.sm,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const Icon(Icons.arrow_drop_down),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EngineStatus extends StatelessWidget {
  const _EngineStatus({required this.server, required this.onTap});
  final TranslationServer? server;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final current = server;
    final kind = current?.provider;
    final badge = kind == null
        ? s.edit
        : kind.onDevice
        ? s.readerTranslationLocal
        : kind.usesModel || kind == TranslationProviderKind.huggingFace
        ? s.readerTranslationAi
        : s.readerTranslationApi;
    return Material(
      color: colors.primaryContainer,
      borderRadius: Space.control,
      child: InkWell(
        key: const ValueKey('reader-translation-engine'),
        borderRadius: Space.control,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.sm,
            vertical: Space.md,
          ),
          child: Row(
            children: [
              Icon(Icons.smart_toy_outlined, color: colors.onPrimaryContainer),
              const SizedBox(width: Space.sm),
              Expanded(
                flex: 2,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      kind?.localizedLabel(s) ?? s.readingRuleNotConfigured,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colors.onPrimaryContainer,
                      ),
                    ),
                    if (current != null && current.model.isNotEmpty)
                      Text(
                        current.model,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: Space.sm),
              Flexible(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primary,
                    borderRadius: Space.control,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Space.sm,
                      vertical: Space.xs,
                    ),
                    child: Text(
                      badge,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colors.onPrimary,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
