import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/community_services.dart';
import '../../community/presentation/community_controls.dart'
    show CommunityFeedback;
import '../../storage/storage_scope.dart';
import '../domain/reading_rules.dart';
import '../domain/saved_translation.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'editors.dart';
import 'saved_translations_page.dart';

class TranslationSettingsPage extends StatefulWidget {
  const TranslationSettingsPage({
    super.key,
    required this.repository,
    this.savedRepository,
    this.service,
    this.bookId,
    this.bookTitle,
  });
  final TranslationRepository repository;
  final SavedTranslationRepository? savedRepository;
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
  _GlossarySync? _syncing;
  bool _resetting = false;

  void _refresh() {
    if (mounted) {
      setState(() {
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

  Future<void> _manage(RuleKind kind, ReadingRules rules) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) => _RuleList(
          repository: widget.repository,
          rules: rules,
          kind: kind,
          bookId: widget.bookId,
          bookTitle: widget.bookTitle,
        ),
      ),
    );
    _refresh();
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
    return Scaffold(
      appBar: AppBar(title: Text(s.readingRuleTitle)),
      body: SafeArea(
        child: FutureBuilder(
          future: _settings,
          builder: (context, result) {
            if (result.connectionState != ConnectionState.done || _resetting) {
              return const Center(child: CircularProgressIndicator());
            }
            final data = result.data;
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
            final theme = Theme.of(context);
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: ListView(
                  padding: const EdgeInsets.all(Space.page),
                  children: [
                    SettingsGroup(
                      children: [
                        ActionTile(
                          icon: Icons.find_replace_rounded,
                          title: s.readingRuleReplacements,
                          subtitle: s.readingRuleReplacementsHint,
                          onTap: () =>
                              _manage(RuleKind.replacement, data.rules),
                        ),
                        ActionTile(
                          icon: Icons.filter_alt_outlined,
                          title: s.readingRuleFilters,
                          subtitle: s.readingRuleFiltersHint,
                          onTap: () => _manage(RuleKind.filter, data.rules),
                        ),
                        ActionTile(
                          icon: Icons.menu_book_rounded,
                          title: s.glossary,
                          subtitle: s.readingRuleGlossaryHint,
                          onTap: () => _manage(RuleKind.glossary, data.rules),
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.md),
                    Text(
                      widget.bookId == null
                          ? s.readingRuleGlobalHint
                          : s.readingRuleBookHint,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: Space.section),
                    SettingsGroup(
                      children: [
                        ActionTile(
                          icon: Icons.translate_rounded,
                          title: s.readingRuleServer,
                          subtitle: server == null
                              ? s.readingRuleNotConfigured
                              : [
                                  server.provider.localizedLabel(s),
                                  if (server.model.isNotEmpty) server.model,
                                  server.origin,
                                  s.readingRuleLanguagePair(
                                    server.source,
                                    server.target,
                                  ),
                                ].join(' · '),
                          onTap: () async {
                            if (await configureServer(
                                  context,
                                  widget.repository,
                                  server,
                                ) ==
                                true) {
                              _refresh();
                            }
                          },
                        ),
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
                                    _refresh();
                                  }
                                },
                              );
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: Space.md),
                    Text(
                      s.readingRuleTranslateHint,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _RuleList extends StatefulWidget {
  const _RuleList({
    required this.repository,
    required this.rules,
    required this.kind,
    required this.bookId,
    required this.bookTitle,
  });
  final TranslationRepository repository;
  final ReadingRules rules;
  final RuleKind kind;
  final int? bookId;
  final String? bookTitle;

  @override
  State<_RuleList> createState() => _RuleListState();
}

class _RuleListState extends State<_RuleList> {
  late ReadingRules rules = widget.rules;
  late int? scope = widget.bookId;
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
      appBar: AppBar(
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

  Widget _header(bool empty) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.bookId != null) ...[
          Wrap(
            spacing: Space.sm,
            children: [
              ChoiceChip(
                label: Text(s.categoryRuleAllBooks),
                selected: scope == null,
                onSelected: _busy ? null : (_) => setState(() => scope = null),
              ),
              ChoiceChip(
                label: Text(s.readingRuleThisBook),
                selected: scope != null,
                onSelected: _busy
                    ? null
                    : (_) => setState(() => scope = widget.bookId),
              ),
            ],
          ),
          if (scope != null && widget.bookTitle != null)
            MetadataLabel(widget.bookTitle!, maxLines: 2),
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
