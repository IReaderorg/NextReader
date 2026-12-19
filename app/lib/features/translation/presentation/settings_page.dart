import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../community/community_services.dart';
import '../domain/reading_rules.dart';
import '../domain/saved_translation.dart';
import '../domain/translation_queue.dart';
import '../domain/translation_settings.dart';
import 'editors.dart';
import 'saved_translations_page.dart';

class TranslationSettingsPage extends StatefulWidget {
  const TranslationSettingsPage({
    super.key,
    required this.repository,
    this.savedRepository,
    this.queue,
    this.bookId,
    this.bookTitle,
  });
  final TranslationRepository repository;
  final SavedTranslationRepository? savedRepository;
  final TranslationQueue? queue;
  final int? bookId;
  final String? bookTitle;

  @override
  State<TranslationSettingsPage> createState() => _SettingsState();
}

class _SettingsState extends State<TranslationSettingsPage> {
  late Future<TranslationSettings> _settings = widget.repository.load();

  void _refresh() {
    if (mounted) {
      setState(() {
        _settings = widget.repository.load();
      });
    }
  }

  Future<void> _reset() async {
    if (!await confirmRemoval(
      context,
      'Reset translation settings?',
      'This deletes the local replacements, glossary and translation server settings.',
    )) {
      return;
    }
    try {
      await widget.repository.reset();
      _refresh();
    } catch (_) {
      if (mounted) notify(context, 'Could not reset translation settings.');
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

  Future<void> _syncGlossariesToSupabase(ReadingRules rules) async {
    final glossaryEntries = [
      for (final r in rules.entries)
        if (r.kind == RuleKind.glossary) r,
    ];
    try {
      for (final entry in glossaryEntries) {
        await communityRepository.syncGlossaryEntry(
          bookKey: entry.bookId == null ? 'global' : 'book-${entry.bookId}',
          bookTitle: entry.bookId == null
              ? 'Global'
              : (widget.bookTitle ?? 'Book ${entry.bookId}'),
          sourceTerm: entry.source,
          targetTerm: entry.target,
          termType: entry.type.name,
          notes: entry.note,
        );
      }
      final remote = await communityRepository.fetchMyGlossaries();
      if (!mounted) return;
      notify(
        context,
        'Synced ${glossaryEntries.length} glossary term(s) to Supabase (${remote.length} remote total).',
      );
    } on CommunityBackendException catch (err) {
      if (mounted) notify(context, err.message);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Text & translation')),
    body: SafeArea(
      child: FutureBuilder(
        future: _settings,
        builder: (context, result) {
          if (result.hasError) {
            return EmptyPanel(
              title: 'Could not load settings',
              message: 'Your books are unchanged. You can retry or clear the damaged settings.',
              action: Wrap(
                children: [
                  TextButton(
                    onPressed: _reset,
                    child: const Text('Reset settings'),
                  ),
                  FilledButton(onPressed: _refresh, child: const Text('Retry')),
                ],
              ),
            );
          }
          final data = result.data;
          if (data == null) {
            return const Center(child: CircularProgressIndicator());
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
                        title: 'Text replacements',
                        subtitle: 'Change words or remove unwanted text while reading',
                        onTap: () => _manage(RuleKind.replacement, data.rules),
                      ),
                      ActionTile(
                        icon: Icons.filter_alt_outlined,
                        title: 'Content filters',
                        subtitle:
                            'Strip watermark lines, ads and translator notes',
                        onTap: () => _manage(RuleKind.filter, data.rules),
                      ),
                      ActionTile(
                        icon: Icons.menu_book_rounded,
                        title: 'Glossary',
                        subtitle:
                            'Choose how to translate names, places and terms',
                        onTap: () => _manage(RuleKind.glossary, data.rules),
                      ),
                    ],
                  ),
                  const SizedBox(height: Space.md),
                  Text(
                    widget.bookId == null
                        ? 'These rules apply to all books. Open a book to add exceptions.'
                        : 'Rules for this book take precedence when the same term appears in both lists.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: Space.section),
                  SettingsGroup(
                    children: [
                      ActionTile(
                        icon: Icons.translate_rounded,
                        title: 'Translation server',
                        subtitle: server == null
                            ? 'Not configured'
                            : [
                                server.provider.label,
                                if (server.model.isNotEmpty) server.model,
                                server.endpoint.host,
                                '${server.source} → ${server.target}',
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
                        title: 'Sync glossaries with Supabase',
                        subtitle:
                            'Upload local glossary terms to glossary_entries',
                        onTap: () => _syncGlossariesToSupabase(data.rules),
                      ),
                      if (widget.savedRepository != null &&
                          widget.queue != null)
                        ActionTile(
                          icon: Icons.bookmarks_outlined,
                          title: 'Saved translations & queue',
                          subtitle: widget.queue!.pendingCount == 0
                              ? 'View saved chapters and background queue'
                              : '${widget.queue!.pendingCount} chapter(s) queued',
                          onTap: () => Navigator.of(context).push<void>(
                            MaterialPageRoute(
                              builder: (_) => SavedTranslationsPage(
                                savedRepository: widget.savedRepository!,
                                queue: widget.queue!,
                                bookId: widget.bookId,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.md),
                  Text(
                    'Choose Translate in the reader to send a chapter to your server. Original books stay unchanged.',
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

  Future<void> _refresh() async {
    final updated = await widget.repository.load();
    if (mounted) setState(() => rules = updated.rules);
  }

  Future<void> _edit([TextRule? entry]) async {
    final changed = await sheet<bool>(
      context,
      RuleEditor(
        repository: widget.repository,
        kind: widget.kind,
        bookId: scope,
        entry: entry,
      ),
    );
    if (changed == true) await _refresh();
  }

  Future<void> _change(ReadingRules Function(ReadingRules) change) async {
    try {
      await widget.repository.editRules(change);
      await _refresh();
    } catch (_) {
      if (mounted) {
        notify(context, 'Could not update the list. Please try again.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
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
          RuleKind.glossary => 'Glossary',
          RuleKind.replacement => 'Text replacements',
          RuleKind.filter => 'Content filters',
        }),
        actions: [
          IconButton(
            tooltip: switch (widget.kind) {
              RuleKind.glossary => 'Add term',
              RuleKind.replacement => 'Add replacement',
              RuleKind.filter => 'Add content filter',
            },
            onPressed: () => _edit(),
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView.builder(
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
                    'Remove matching lines'
                  else if (entry.target.isEmpty)
                    'Remove matches'
                  else
                    entry.target,
                  if (glossary) entry.type.label,
                  if (entry.isRegex) 'Regex',
                  if (entry.matchCase) 'Match case',
                  if (entry.note.isNotEmpty) entry.note,
                ];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    entry.source,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    detail.join(' · '),
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => _edit(entry),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Semantics(
                        label: 'Enable ${entry.source}',
                        child: Switch(
                          value: entry.enabled,
                          onChanged: (_) =>
                              _change((list) => list.put(entry.toggle())),
                        ),
                      ),
                      if (!glossary && entries.length > 1 && search.isEmpty)
                        PopupMenuButton<int>(
                          tooltip: 'Reorder replacement',
                          onSelected: (direction) =>
                              _change((list) => list.move(entry.id, direction)),
                          itemBuilder: (_) => [
                            if (index > 1)
                              const PopupMenuItem(
                                value: -1,
                                child: Text('Move up'),
                              ),
                            if (index < entries.length)
                              const PopupMenuItem(
                                value: 1,
                                child: Text('Move down'),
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

  Widget _header(bool empty) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.bookId != null) ...[
        Wrap(
          spacing: Space.sm,
          children: [
            ChoiceChip(
              label: const Text('All books'),
              selected: scope == null,
              onSelected: (_) => setState(() => scope = null),
            ),
            ChoiceChip(
              label: const Text('This book'),
              selected: scope != null,
              onSelected: (_) => setState(() => scope = widget.bookId),
            ),
          ],
        ),
        if (scope != null && widget.bookTitle != null)
          Text(widget.bookTitle!, maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: Space.md),
      ],
      TextField(
        decoration: const InputDecoration(
          prefixIcon: Icon(Icons.search_rounded),
          labelText: 'Search',
        ),
        onChanged: (value) =>
            setState(() => search = value.trim().toLowerCase()),
      ),
      const SizedBox(height: Space.md),
      Text(switch (widget.kind) {
        RuleKind.glossary => 'Before translation, longer terms match first. Notes stay on this device.',
        RuleKind.replacement => 'Literal replacements run from top to bottom. A blank replacement removes a match.',
        RuleKind.filter => 'Content filters strip matching lines before reading and before translation.',
      }, style: Theme.of(context).textTheme.bodyMedium),
      if (empty) ...[
        const SizedBox(height: Space.section),
        Text(
          search.isNotEmpty
              ? 'No matches'
              : switch (widget.kind) {
                  RuleKind.glossary => 'No terms yet',
                  RuleKind.replacement => 'No replacements yet',
                  RuleKind.filter => 'No content filters yet',
                },
          style: Theme.of(context).textTheme.titleMedium,
          textAlign: TextAlign.center,
        ),
      ],
    ],
  );
}
