import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/community_services.dart';
import '../../community/presentation/community_controls.dart'
    show CommunityFeedback;
import '../../storage/storage_scope.dart';
import '../domain/reading_rules.dart';
import '../domain/saved_translation.dart';
import '../domain/shared_translation.dart';
import 'shared_settings.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'catalog_translation.dart';
import 'editors.dart';
import 'saved_translations_page.dart';

part 'rule_book_picker.dart';

class TranslationSettingsPage extends StatefulWidget {
  const TranslationSettingsPage({
    super.key,
    required this.repository,
    this.savedRepository,
    this.shared,
    this.service,
    this.bookId,
    this.bookTitle,
  });
  final TranslationRepository repository;
  final SavedTranslationRepository? savedRepository;
  final SharedTranslations? shared;
  final TranslationService? service;
  final int? bookId;
  final String? bookTitle;

  @override
  State<TranslationSettingsPage> createState() => _SettingsState();
}

enum _GlossarySync { preparing, uploading }

class _SettingsState extends State<TranslationSettingsPage> {
  late Future<TranslationSettings> _settings = widget.repository.load();
  Future<TranslationSnapshot>? _queue;
  TranslationSettings? _changed;

  void _rulesChanged(TranslationSettings next) {
    if (mounted) setState(() => _changed = next);
  }

  _GlossarySync? _syncing;
  bool _resetting = false;

  void _refresh() {
    if (mounted) {
      setState(() {
        _changed = null;
        _settings = widget.repository.load();
      });
    }
  }

  Future<void> _reset() async {
    if (_resetting) return;
    final s = context.l10n;
    if (!await confirmReaderAction(
          context,
          s.readingRuleResetTitle,
          s.readingRuleResetHint,
          action: s.reset,
        ) ||
        !mounted) {
      return;
    }
    setState(() => _resetting = true);
    try {
      await widget.repository.reset();
      _refresh();
    } catch (error) {
      if (!mounted) return;
      if (error is RuleFailure && error.issue == RuleIssue.stale) {
        _refresh();
        notify(context, context.l10n.readingRuleStale);
      } else {
        notify(context, context.l10n.readingRuleResetFailed);
      }
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  Future<void> _syncGlossaries(int revision) async {
    if (_syncing != null) return;
    final services = AppServicesScope.maybeOf(context);
    final community = services?.community ?? communityRepository;
    setState(() => _syncing = _GlossarySync.preparing);
    try {
      final config = await (services?.syncConfig ?? syncConfigStore).load();
      if (!mounted) return;
      final s = context.l10n;
      final destination = config.authUrl;
      if (config.requiresReview || destination == null || destination.isEmpty) {
        notify(
          context,
          config.requiresReview ? s.syncConfigReview : s.cloudProjectHint,
        );
        return;
      }
      final approved = await confirmReaderAction(
        context,
        s.readingRuleSync,
        s.readingRuleSyncConfirm(destination),
        action: s.cloudUpload,
      );
      if (!mounted || !approved) return;
      setState(() => _syncing = _GlossarySync.uploading);
      final uploaded = await community.syncReadingGlossary(
        revision: revision,
        configRevision: config.revision,
        approvedUrl: destination,
      );
      if (mounted) {
        notify(context, context.l10n.readingRuleSyncResult(uploaded));
      }
    } on CommunityBackendException catch (error) {
      if (!mounted) return;
      if (error.issue == CommunityIssue.stale) _refresh();
      final s = context.l10n;
      notify(context, switch (error.issue) {
        CommunityIssue.conflict => s.readingRuleSyncConflict,
        CommunityIssue.stale => s.readingRuleSyncStale,
        CommunityIssue.partial => s.readingRuleSyncPartial,
        _ => s.communityFailure(error.issue),
      });
    } catch (_) {
      if (mounted) notify(context, context.l10n.readingRuleSyncFailed);
    } finally {
      if (mounted) setState(() => _syncing = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final scrollTabs =
        MediaQuery.sizeOf(context).width < 380 ||
        MediaQuery.textScalerOf(context).scale(14) > 17;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.suiteTitle),
          bottom: TabBar(
            isScrollable: scrollTabs,
            tabAlignment: scrollTabs ? TabAlignment.start : TabAlignment.fill,
            labelPadding: EdgeInsets.symmetric(
              horizontal: scrollTabs ? Space.md : Space.xs,
            ),
            tabs: [
              for (final name in [
                s.suiteModels,
                s.suiteStyle,
                s.glossary,
                s.suiteCleanup,
              ])
                Tab(
                  height: 58,
                  child: Text(name, maxLines: 2, textAlign: TextAlign.center),
                ),
            ],
          ),
        ),
        body: SafeArea(
          child: FutureBuilder(
            future: _settings,
            builder: (context, result) {
              if (result.connectionState != ConnectionState.done ||
                  _resetting) {
                return const Center(child: CircularProgressIndicator());
              }
              final data = _changed ?? result.data;
              if (result.hasError || data == null) {
                return EmptyPanel(
                  title: s.readingRuleLoadFailed,
                  message: s.readingRuleLoadHint,
                  action: Wrap(
                    children: [
                      TextButton(
                        onPressed: _reset,
                        child: Text(s.readingRuleResetSettings),
                      ),
                      FilledButton(onPressed: _refresh, child: Text(s.retry)),
                    ],
                  ),
                );
              }
              final server = data.server;
              return Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: TranslationServerEditor(
                    repository: widget.repository,
                    server: server,
                    savedModels: data.savedModels,
                    onConflict: () async {
                      if (mounted) {
                        notify(context, context.l10n.readingRuleServerConflict);
                      }
                    },
                    panels: (
                      refresh: _refresh,
                      actions: SettingsGroup(
                        children: [
                          if ((widget.service, server) case (
                            final CatalogTranslator translator,
                            final TranslationServer provider,
                          ))
                            CatalogTranslationTile(
                              service: translator,
                              server: provider,
                              revision: data.rules.revision,
                            ),
                          if ((widget.shared, ReadingScope.maybeOf(context))
                              case (final shared?, final reading?))
                            ActionTile(
                              icon: Icons.people_outline_rounded,
                              title: s.sharingTitle,
                              subtitle: s.sharingSettingsHint,
                              onTap: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => CommunityTranslationSettings(
                                    repository: shared,
                                    reading: reading,
                                  ),
                                ),
                              ),
                            ),
                          if (widget.savedRepository != null &&
                              widget.service != null)
                            FutureBuilder<TranslationSnapshot>(
                              future: _queue ??= widget.service!.state(),
                              builder: (context, state) {
                                final count =
                                    state.data
                                        ?.background(bookId: widget.bookId)
                                        .where((task) => task.isActive)
                                        .length ??
                                    0;
                                return ActionTile(
                                  icon: Icons.bookmarks_outlined,
                                  title: s.readingRuleSavedQueue,
                                  subtitle: count == 0
                                      ? s.readingRuleSavedQueueHint
                                      : s.readingRuleQueued(count),
                                  onTap: () async {
                                    await Navigator.of(context).push<void>(
                                      MaterialPageRoute(
                                        builder: (_) => SavedTranslationsPage(
                                          shared: widget.shared,
                                          savedRepository:
                                              widget.savedRepository!,
                                          service: widget.service!,
                                          repository: widget.repository,
                                          bookId: widget.bookId,
                                        ),
                                      ),
                                    );
                                    if (mounted) {
                                      _queue = null;
                                      setState(() {});
                                    }
                                  },
                                );
                              },
                            ),
                        ],
                      ),
                      glossary: ReadingRuleList(
                        repository: widget.repository,
                        rules: data.rules,
                        kind: RuleKind.glossary,
                        bookId: widget.bookId,
                        bookTitle: widget.bookTitle,
                        onUpdated: _rulesChanged,
                        extra: SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.cloud_sync_outlined,
                              title: s.readingRuleSync,
                              subtitle: s.readingRuleSyncHint,
                              onTap: _syncing != null
                                  ? null
                                  : () => _syncGlossaries(data.rules.revision),
                            ),
                            if (_syncing == _GlossarySync.uploading)
                              const LinearProgressIndicator(),
                          ],
                        ),
                      ),
                      cleanup: ReadingRuleList(
                        repository: widget.repository,
                        rules: data.rules,
                        kind: RuleKind.replacement,
                        bookId: widget.bookId,
                        bookTitle: widget.bookTitle,
                        onUpdated: _rulesChanged,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class ReadingRuleList extends StatefulWidget {
  const ReadingRuleList({
    super.key,
    required this.repository,
    required this.rules,
    required this.kind,
    required this.bookId,
    required this.bookTitle,
    this.extra,
    this.onUpdated,
  });
  final Widget? extra;
  final ValueChanged<TranslationSettings>? onUpdated;
  final TranslationRepository repository;
  final ReadingRules rules;
  final RuleKind kind;
  final int? bookId;
  final String? bookTitle;

  @override
  State<ReadingRuleList> createState() => _ReadingRuleListState();
}

class _ReadingRuleListState extends State<ReadingRuleList> {
  late ReadingRules rules = widget.rules;
  late Future<List<TextRule>>? _presets = switch (widget.repository) {
    final RuleTools tools
        when widget.kind == RuleKind.replacement && widget.onUpdated != null =>
      tools.cleanupPresets(),
    _ => null,
  };

  @override
  void didUpdateWidget(ReadingRuleList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rules.revision > rules.revision) rules = widget.rules;
  }

  Future<void> _filters() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ReadingRuleList(
          repository: widget.repository,
          rules: rules,
          kind: RuleKind.filter,
          bookId: scope,
          bookTitle: scopeTitle,
        ),
      ),
    );
    await _reload();
  }

  late int? scope = widget.bookId;
  late String? scopeTitle = widget.bookTitle;

  Future<void> _chooseBook(RuleTools tools) async {
    final book = await sheet<RuleBook>(
      context,
      _RuleBookPicker(tools: tools, kind: widget.kind),
    );
    if (book == null || !mounted) return;
    setState(() {
      scope = book.id;
      scopeTitle = book.title;
    });
  }

  String search = '';
  bool get glossary => widget.kind == RuleKind.glossary;
  bool get filter => widget.kind == RuleKind.filter;
  bool _busy = false;
  bool _reloadFailed = false;

  Future<void> _reload() async {
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final updated = await widget.repository.load();
      if (mounted) {
        setState(() {
          rules = updated.rules;
          _reloadFailed = false;
        });
        widget.onUpdated?.call(updated);
      }
    } catch (_) {
      if (mounted) setState(() => _reloadFailed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([TextRule? entry]) async {
    if (_busy || _reloadFailed) return;
    final changed = await sheet<bool>(
      context,
      RuleEditor(
        repository: widget.repository,
        kind: widget.kind,
        bookId: scope,
        entry: entry,
        revision: rules.revision,
        onConflict: _reload,
      ),
    );
    if (changed == true) await _reload();
  }

  Future<void> _change(Future<void> Function(int revision) save) async {
    if (_busy || _reloadFailed) return;
    setState(() => _busy = true);
    try {
      await save(rules.revision);
      await _reload();
    } catch (error) {
      final issue = error is RuleFailure ? error.issue : RuleIssue.storage;
      if (issue == RuleIssue.stale) await _reload();
      if (mounted && !_reloadFailed) {
        notify(context, issue.message(context.l10n));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final entries = rules.entries
        .where(
          (rule) =>
              rule.kind == widget.kind &&
              rule.bookId == scope &&
              (search.isEmpty ||
                  rule.source.toLowerCase().contains(search) ||
                  rule.target.toLowerCase().contains(search) ||
                  rule.note.toLowerCase().contains(search)),
        )
        .toList();
    return Scaffold(
      appBar: widget.onUpdated != null
          ? null
          : AppBar(
              title: Text(switch (widget.kind) {
                RuleKind.glossary => s.glossary,
                RuleKind.replacement => s.readingRuleReplacements,
                RuleKind.filter => s.readingRuleFilters,
              }),
              actions: [
                IconButton(
                  tooltip: widget.kind.addLabel(s),
                  onPressed: _busy || _reloadFailed ? null : () => _edit(),
                  icon: const Icon(Icons.add_rounded),
                ),
              ],
            ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: _reloadFailed
                ? EmptyPanel(
                    title: s.readingRuleReloadFailed,
                    message: s.savedTranslationStorageHint,
                    action: FilledButton(
                      onPressed: _busy ? null : _reload,
                      child: Text(s.retry),
                    ),
                  )
                : ListView.builder(
                    key: PageStorageKey(widget.kind),
                    primary: false,
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(
                      Space.page,
                      Space.sm,
                      Space.page,
                      Space.xl,
                    ),
                    itemCount: entries.length + 1,
                    itemBuilder: (context, index) {
                      if (index == 0) return _header(entries.isEmpty);
                      final entry = entries[index - 1];
                      final detail = [
                        if (filter)
                          s.readingRuleRemoveLines
                        else if (entry.target.isEmpty)
                          s.readingRuleRemoveMatches
                        else
                          entry.target,
                        if (glossary) entry.type.label(s),
                        if (entry.isRegex) s.readingRuleRegex,
                        if (entry.matchCase) s.readingRuleMatchCase,
                        if (entry.note.isNotEmpty) entry.note,
                      ];
                      return ListTile(
                        key: ValueKey(entry.id),
                        contentPadding: EdgeInsets.zero,
                        title: MetadataLabel(entry.source, maxLines: 3),
                        subtitle: Text(
                          detail.join(' · '),
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: _busy ? null : () => _edit(entry),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Semantics(
                              label: s.readingRuleEnable(entry.source),
                              child: Switch(
                                value: entry.enabled,
                                onChanged: _busy
                                    ? null
                                    : (_) => _change(
                                        (revision) => widget.repository.putRule(
                                          entry.toggle(),
                                          revision: revision,
                                        ),
                                      ),
                              ),
                            ),
                            if (!glossary &&
                                entries.length > 1 &&
                                search.isEmpty)
                              PopupMenuButton<int>(
                                enabled: !_busy,
                                tooltip: s.readingRuleReorder,
                                onSelected: (direction) => _change(
                                  (revision) => widget.repository.moveRule(
                                    entry.id,
                                    direction,
                                    revision: revision,
                                  ),
                                ),
                                itemBuilder: (_) => [
                                  if (index > 1)
                                    PopupMenuItem(
                                      value: -1,
                                      child: Text(s.readingRuleMoveUp),
                                    ),
                                  if (index < entries.length)
                                    PopupMenuItem(
                                      value: 1,
                                      child: Text(s.readingRuleMoveDown),
                                    ),
                                ],
                              ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }

  Widget _presetGroup(Future<List<TextRule>> presets) {
    final s = context.l10n;
    return FutureBuilder<List<TextRule>>(
      future: presets,
      builder: (context, result) {
        final rows = result.data;
        if (result.hasError) {
          return TextButton(
            onPressed: () => setState(() {
              _presets = (widget.repository as RuleTools).cleanupPresets();
            }),
            child: Text(s.retry),
          );
        }
        if (rows == null) return const LinearProgressIndicator();
        return Card(
          color: Theme.of(context).colorScheme.surfaceContainer,
          margin: const EdgeInsets.only(bottom: Space.lg),
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.cleanupPresets,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  scope == null
                      ? s.readingRuleGlobalHint
                      : s.readingRuleBookHint,
                ),
                for (final preset in rows) _preset(preset),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _preset(TextRule preset) {
    final s = context.l10n;
    final current = rules.entries
        .where(
          (rule) =>
              rule.kind == RuleKind.filter &&
              rule.bookId == scope &&
              rule.source == preset.source &&
              rule.isRegex == preset.isRegex &&
              rule.matchCase == preset.matchCase,
        )
        .firstOrNull;
    final (label, hint) = switch (preset.id) {
      'navigation' => (s.cleanupNavigation, s.suiteNavigation),
      'promotion' => (s.cleanupPromotion, s.suitePromotion),
      'watermark' => (s.cleanupWatermark, s.suiteWatermark),
      'brackets' => (s.cleanupBrackets, s.suiteBrackets),
      _ => (preset.source, s.readingRuleRemoveLines),
    };
    return SwitchListTile.adaptive(
      key: ValueKey(preset.id),
      title: Text(label),
      subtitle: Text(hint),
      contentPadding: EdgeInsets.zero,
      value: current?.enabled ?? false,
      onChanged: _busy || _reloadFailed
          ? null
          : (enabled) {
              final rule =
                  current?.toggle() ??
                  TextRule(
                    id: '',
                    source: preset.source,
                    target: preset.target,
                    kind: preset.kind,
                    bookId: scope,
                    enabled: enabled,
                    isRegex: preset.isRegex,
                    matchCase: preset.matchCase,
                  );
              _change(
                (revision) =>
                    widget.repository.putRule(rule, revision: revision),
              );
            },
    );
  }

  Widget _header(bool empty) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.onUpdated != null) ...[
          if (_presets case final presets?) _presetGroup(presets),
          Row(
            children: [
              Expanded(
                child: Text(
                  glossary ? s.suiteDictionary : s.suiteReplacements,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(width: Space.xs),
              Flexible(
                fit: FlexFit.loose,
                child: FilledButton.icon(
                  onPressed: _busy || _reloadFailed ? null : () => _edit(),
                  icon: const Icon(Icons.add),
                  label: Text(widget.kind.addLabel(s)),
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.sm),
        ],
        if (widget.bookId != null || widget.repository is RuleTools) ...[
          Wrap(
            spacing: Space.sm,
            children: [
              ChoiceChip(
                label: Text(s.categoryRuleAllBooks),
                selected: scope == null,
                onSelected: _busy ? null : (_) => setState(() => scope = null),
              ),
              if (widget.bookId != null)
                ChoiceChip(
                  label: Text(s.readingRuleThisBook),
                  selected: scope == widget.bookId,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                          scope = widget.bookId;
                          scopeTitle = widget.bookTitle;
                        }),
                ),
              if (widget.repository case final RuleTools tools)
                ActionChip(
                  avatar: const Icon(Icons.library_books_outlined),
                  label: Text(s.cleanupBooks),
                  onPressed: _busy ? null : () => _chooseBook(tools),
                ),
            ],
          ),
          if (scope != null && scopeTitle != null)
            MetadataLabel(scopeTitle!, maxLines: 2),
          const SizedBox(height: Space.md),
        ],
        TextField(
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search_rounded),
            labelText: s.search,
          ),
          onChanged: (value) =>
              setState(() => search = value.trim().toLowerCase()),
        ),
        const SizedBox(height: Space.md),
        Text(switch (widget.kind) {
          RuleKind.glossary => s.readingRuleGlossaryInfo,
          RuleKind.replacement => s.readingRuleReplacementsInfo,
          RuleKind.filter => s.readingRuleFiltersInfo,
        }, style: Theme.of(context).textTheme.bodyMedium),
        if (widget.onUpdated != null && !glossary)
          ActionTile(
            icon: Icons.filter_alt_outlined,
            title: s.readingRuleFilters,
            subtitle: s.readingRuleFiltersHint,
            onTap: _busy ? null : _filters,
          ),
        ?widget.extra,
        if (_busy) const LinearProgressIndicator(),
        if (empty) ...[
          const SizedBox(height: Space.section),
          Text(
            search.isNotEmpty
                ? s.noMatchesFound
                : switch (widget.kind) {
                    RuleKind.glossary => s.readingRuleEmptyGlossary,
                    RuleKind.replacement => s.readingRuleEmptyReplacements,
                    RuleKind.filter => s.readingRuleEmptyFilters,
                  },
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}
