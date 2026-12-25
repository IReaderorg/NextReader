import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../downloads/domain/linked_library.dart';
import '../../migration/domain/migration.dart' show MigrationRow;
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../domain/library.dart';
import '../domain/provider_links.dart';
import '../domain/shelf/shelf_queries.dart';
import '../domain/shelf/shelf_view.dart';
import 'book_lookup.dart';
import 'chapter_actions/chapter_view.dart' show ChapterSearch;
import 'open_library_book.dart';

part 'provider_links_editor.dart';
part 'provider_recovery_page.dart';

String _issue(AppStrings s, Object? error) =>
    switch (ProviderLinkFailure.reason(error)) {
      ProviderLinkIssue.invalid => s.providerInvalid,
      ProviderLinkIssue.limit => s.providerLimit,
      ProviderLinkIssue.stale => s.providerStale,
      ProviderLinkIssue.damaged => s.providerDamaged,
      ProviderLinkIssue.unavailable => s.providerFailed,
    };

Map<String, String> _kinds(AppStrings s) => {
  'novel': s.presetNovel,
  'manga': s.presetManga,
  'manhwa': s.providerManhwa,
  'manhua': s.providerManhua,
  'movie': s.providerMovie,
  'series': s.providerSeries,
};

Map<String, String> _schemes(AppStrings s) => {
  'isbn': s.providerIsbn,
  'anilist': s.trackerAniList,
  'mal': s.trackerMyAnimeList,
  'tmdb': s.providerTmdb,
  'imdb': s.providerImdb,
};

String _summary(AppStrings s, ProviderEdition item) => [
  _kinds(s)[item.kind] ?? item.kind,
  if (item.language.isNotEmpty) item.language,
  if (item.translationGroup.isNotEmpty) item.translationGroup,
  if (item.preferred) s.providerPreferred,
].join(' · ');

String _identifier(AppStrings s, ProviderIdentifier id) =>
    [_schemes(s)[id.scheme] ?? id.scheme, id.value].join(' · ');

class ProviderLinksPage extends StatefulWidget {
  const ProviderLinksPage({
    super.key,
    required this.book,
    required this.library,
    required this.settings,
    required this.registry,
    required this.repository,
    required this.canMigrate,
    this.onRecovered,
  });

  final Book book;
  final LinkedLibrary library;
  final ReadingPreferences settings;
  final SourceRegistry registry;
  final ProviderLinksRepository repository;
  final bool canMigrate;
  final VoidCallback? onRecovered;

  @override
  State<ProviderLinksPage> createState() => _ProviderLinksPageState();
}

enum _Action { edit, prefer, recover, remove }

const _recoverableKinds = {
  'novel', 'book', 'text', 'manga', 'manhwa', 'manhua', 'comic', 'webtoon',
};

class _ProviderLinksPageState extends State<ProviderLinksPage> {
  ProviderState? _state;
  LinkedBook? _active;
  Map<int, Book> _books = const {};
  ProviderLinkIssue? _error;
  bool _busy = false;
  bool _sourcesFailed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  // A deleted target must not prevent the user from unlinking it. Use one
  // bounded shelf read normally, isolating missing IDs only on a stale read.
  Future<List<Book>> _targets(List<int> ids) async {
    final library = widget.library;
    try {
      return await library.shelfPage(ids);
    } on StaleShelf {
      if (ids.length == 1 || !mounted) return const [];
      final middle = ids.length ~/ 2;
      final first = await _targets(ids.sublist(0, middle));
      if (!mounted) return const [];
      final second = await _targets(ids.sublist(middle));
      return [...first, ...second];
    }
  }

  Future<void> _load({ProviderState? saved}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final state = saved ?? await widget.repository.load(widget.book.id);
      if (!mounted) return;
      final active = await widget.library.linkedBook(widget.book.id);
      if (!mounted) return;
      final ids = <int>{
        widget.book.id,
        for (final item in state.editions)
          if (item.localBookId case final id?) id,
      };
      final books = await _targets(ids.toList());
      if (!mounted) return;
      if (!books.any((book) => book.id == widget.book.id)) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
      try {
        await widget.registry.load();
        _sourcesFailed = false;
      } catch (_) {
        // Local editions and their identifiers remain editable offline.
        _sourcesFailed = true;
      }
      if (!mounted) return;
      setState(() {
        _state = state;
        _active = active;
        _books = {for (final book in books) book.id: book};
      });
    } catch (error) {
      if (mounted) setState(() => _error = ProviderLinkFailure.reason(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _canRecover(ProviderEdition item) {
    if (widget.repository is! ProviderRecoveryRepository ||
        (!widget.canMigrate && _active == null) ||
        !_recoverableKinds.contains(item.kind)) {
      return false;
    }
    final id = item.localBookId;
    if (id != null) return id != widget.book.id && _books.containsKey(id);
    final active = _active;
    if (active == null || item.sourceId != active.sourceId) return true;
    final url = active.details.book.url.toString();
    return url != item.bookUrl && !item.aliases.contains(url);
  }

  Future<void> _change(_Action action, [ProviderEdition? item]) async {
    final state = _state;
    if (_busy || state == null) return;
    ProviderState? saved;
    setState(() => _busy = true);
    try {
      if (action == _Action.recover && item != null) {
        if (!_canRecover(item)) return;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => _ProviderRecoveryPage(
              owner: widget,
              edition: item,
              repository: widget.repository as ProviderRecoveryRepository,
            ),
          ),
        );
      } else if (action == _Action.edit) {
        saved = await Navigator.of(context).push<ProviderState>(
          MaterialPageRoute(
            builder: (_) => _EditionEditor(
              owner: widget,
              state: state,
              original: item,
              active: _active,
              books: _books,
            ),
          ),
        );
      } else if (item != null) {
        saved = await _review(
          context,
          widget,
          state,
          item,
          action == _Action.remove ? null : item.withPreference(!item.preferred),
          _books,
        );
      }
    } catch (error) {
      if (mounted) notify(context, _issue(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (saved != null) notify(context, context.l10n.providerSaved);
    if (saved != null || action == _Action.edit || action == _Action.recover) {
      await _load(saved: saved);
    }
  }

  Future<void> _lookup() async {
    if (_busy) return;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        mounted &&
        ModalRoute.of(context)?.isCurrent == true &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!current()) return;
    final id = await _askIdentifier(context, lookup: true);
    if (id == null || !mounted || !current()) return;
    setState(() => _busy = true);
    try {
      final matches = await widget.repository.resolve(id);
      if (!mounted || !current()) return;
      final chosen = await sheet<ProviderMatch>(
        context,
        ListView.builder(
          padding: Space.sheet,
          shrinkWrap: true,
          itemCount: matches.length + 1,
          itemBuilder: (context, index) {
            final s = context.l10n;
            if (index == 0) {
              return ListTile(
                title: Text(_identifier(s, id)),
                subtitle: Text(
                  matches.isEmpty ? s.noResultsFound : s.providerLookup,
                ),
              );
            }
            final match = matches[index - 1];
            return _MatchTile(
              match: match,
              onTap: () => Navigator.pop(context, match),
            );
          },
        ),
      );
      if (!mounted || !current() || chosen == null) return;
      if (chosen.bookId == widget.book.id) {
        Navigator.pop(context);
        return;
      }
      await openBookById(
        context,
        library: widget.library,
        id: chosen.bookId,
        current: current,
        open: (book, active) => openLibraryBook(
          context,
          book: book,
          library: widget.library,
          settings: widget.settings,
          stillCurrent: active,
        ),
      );
    } catch (error) {
      if (mounted && current()) notify(context, _issue(context.l10n, error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final state = _state;
    final error = _error;
    return Scaffold(
      appBar: AppBar(
        title: Text(s.providerLinks),
        actions: [
          IconButton(
            tooltip: s.providerLookup,
            onPressed: _busy ? null : _lookup,
            icon: const Icon(Icons.manage_search_rounded),
          ),
          IconButton(
            tooltip: s.refresh,
            onPressed: _busy ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: error != null
                ? EmptyPanel(
                    title: s.providerLinks,
                    message: _issue(s, ProviderLinkFailure(error)),
                    action: FilledButton(
                      onPressed: () => _load(),
                      child: Text(s.retry),
                    ),
                  )
                : state == null
                ? const Center(child: CircularProgressIndicator())
                : StreamBuilder<void>(
                    stream: widget.registry.changes,
                    builder: (_, _) => _content(context, state),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context, ProviderState state) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final book = _books[widget.book.id] ?? widget.book;
    final activeId = _active?.sourceId;
    final active = activeId == null ? null : widget.registry.find(activeId);
    return ListView.builder(
      padding: Space.sheet,
      itemCount: state.editions.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(book.title, style: theme.textTheme.titleLarge),
              const SizedBox(height: Space.sm),
              Text(s.providerLinksHint),
              if (_sourcesFailed) Text(s.sourceHubLoadFailed),
              if (activeId != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.public_rounded),
                  title: Text(s.providerCurrent),
                  subtitle: Text(
                    active == null
                        ? s.providerMissing
                        : [active.source.name, if (!active.enabled) s.disabled]
                            .join(' · '),
                  ),
                ),
              const SizedBox(height: Space.md),
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.sm,
                children: [
                  FilledButton.icon(
                    onPressed: _busy ? null : () => _change(_Action.edit),
                    icon: const Icon(Icons.add_link_rounded),
                    label: Text(s.providerAddEdition),
                  ),
                  if (widget.canMigrate)
                    OutlinedButton.icon(
                      onPressed: _busy ? null : () => Navigator.pop(context, true),
                      icon: const Icon(Icons.swap_horiz_rounded),
                      label: Text(s.migrate),
                    ),
                ],
              ),
              const SizedBox(height: Space.lg),
              if (_busy)
                const LinearProgressIndicator()
              else if (state.editions.isEmpty)
                Text(s.providerLinksEmpty),
            ],
          );
        }
        final item = state.editions[index - 1];
        final local = item.localBookId;
        final source = widget.registry.find(item.sourceId ?? '');
        return ListTile(
          key: ValueKey(item.key),
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            item.preferred
                ? Icons.star_rounded
                : local != null
                ? Icons.library_books_outlined
                : Icons.public_rounded,
            color: item.preferred ? theme.colorScheme.primary : null,
          ),
          title: Text(item.title),
          subtitle: Text([
            _summary(s, item),
            if (local != null)
              [s.providerLocalBook, _books[local]?.title ?? s.shelfBookMissing(local)]
                  .join(' · ')
            else if (source != null)
              [source.source.name, if (!source.enabled) s.disabled].join(' · ')
            else
              s.providerMissing,
            if (item.externalIds.isNotEmpty)
              item.externalIds.map((id) => _identifier(s, id)).join('  ·  '),
          ].join('\n')),
          onTap: _busy ? null : () => _change(_Action.edit, item),
          trailing: PopupMenuButton<_Action>(
            enabled: !_busy,
            onSelected: (action) => _change(action, item),
            itemBuilder: (_) => [
              PopupMenuItem(value: _Action.edit, child: Text(s.edit)),
              CheckedPopupMenuItem(
                value: _Action.prefer,
                checked: item.preferred,
                child: Text(s.providerPreferred),
              ),
              if (_canRecover(item))
                PopupMenuItem(
                  value: _Action.recover,
                  child: Text(s.providerRecover),
                ),
              PopupMenuItem(
                value: _Action.remove,
                child: Text(s.providerRemoveEdition),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MatchTile extends StatelessWidget {
  const _MatchTile({required this.match, this.onTap});
  final ProviderMatch match;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return ListTile(
      title: Text(match.title),
      subtitle: Text([
        _kinds(s)[match.kind] ?? match.kind,
        '#${match.bookId}',
      ].join(' · ')),
      onTap: onTap,
      trailing: onTap == null ? null : const Icon(Icons.chevron_right_rounded),
    );
  }
}

Future<ProviderState?> _review(
  BuildContext context,
  ProviderLinksPage owner,
  ProviderState state,
  ProviderEdition? before,
  ProviderEdition? after,
  Map<int, Book> books,
) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final sourceId = after?.sourceId;
  final source = sourceId == null ? null : owner.registry.find(sourceId);
  final changedTarget = sourceId != null &&
      (sourceId != before?.sourceId || after?.bookUrl != before?.bookUrl);
  if (changedTarget && source?.enabled != true) {
    notify(context, context.l10n.providerMissing);
    return null;
  }
  bool current() =>
      context.mounted &&
      ModalRoute.of(context)?.isCurrent == true &&
      identical(security, SecurityScope.maybeOf(context)) &&
      security?.sealed != true &&
      security?.coverSession == session &&
      (sourceId == null || identical(source, owner.registry.find(sourceId)));
  if (!current()) return null;
  final review = await owner.repository.preview(state.edit(before, after));
  if (!context.mounted || !current()) return null;
  final rows = review.state.editions;
  final oldKeys = state.editions.map((row) => row.key).toSet();
  final proposed = before == null
      ? rows.where((row) => !oldKeys.contains(row.key)).singleOrNull
      : rows.where((row) => row.key == before.key).singleOrNull;
  if (state.bookId != review.state.bookId ||
      (after == null) != (proposed == null)) {
    throw const ProviderLinkFailure(ProviderLinkIssue.stale);
  }
  final replaced = state.editions.where(
    (old) =>
        old.preferred &&
        old.key != before?.key &&
        rows.any((row) => row.key == old.key && !row.preferred),
  );
  final approved = await sheet<bool>(
    context,
    StreamBuilder<void>(
      stream: owner.registry.changes,
      builder: (context, _) {
        final s = context.l10n;
        final theme = Theme.of(context);
        final lock = SecurityScope.maybeOf(context);
        if (!identical(lock, security) ||
            lock?.sealed == true ||
            lock?.coverSession != session ||
            (sourceId != null &&
                !identical(source, owner.registry.find(sourceId)))) {
          return EmptyPanel(
            title: s.providerReview,
            message: s.providerStale,
            action: TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.close),
            ),
          );
        }
        Widget details(ProviderEdition item) {
          final local = item.localBookId;
          final provider = owner.registry.find(item.sourceId ?? '');
          return Card.filled(
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(item.title, style: theme.textTheme.titleMedium),
                  Text(_summary(s, item)),
                  const SizedBox(height: Space.sm),
                  if (local != null)
                    Text([
                      s.providerLocalBook,
                      '#$local',
                      if (books[local] case final book?) book.title,
                    ].join(' · '))
                  else ...[
                    Text(provider?.source.name ?? s.providerMissing),
                    Text(item.bookUrl ?? '', textDirection: TextDirection.ltr),
                  ],
                  if (item.aliases.isNotEmpty) ...[
                    const SizedBox(height: Space.sm),
                    Text(s.providerAliases, style: theme.textTheme.labelLarge),
                    for (final url in item.aliases)
                      Text(url, textDirection: TextDirection.ltr),
                  ],
                  if (item.externalIds.isNotEmpty) ...[
                    const SizedBox(height: Space.sm),
                    Text(s.providerIdentifiers, style: theme.textTheme.labelLarge),
                    for (final id in item.externalIds) Text(_identifier(s, id)),
                  ],
                ],
              ),
            ),
          );
        }

        return ListView(
          padding: Space.sheet,
          shrinkWrap: true,
          children: [
            Text(
              after == null ? s.providerRemoveEdition : s.providerReview,
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: Space.sm),
            Text(after == null ? s.providerRemoveHint : s.providerLinksHint),
            const SizedBox(height: Space.md),
            if (before != null) details(before),
            if (before != null && proposed != null)
              const Icon(Icons.arrow_downward_rounded),
            if (proposed != null) details(proposed),
            if (replaced.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(s.providerPreferredReplace),
              for (final item in replaced) Text(item.title),
            ],
            if (review.matches.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(s.providerMatches, style: theme.textTheme.titleMedium),
              Text(s.providerMatchesHint),
              for (final match in review.matches) _MatchTile(match: match),
            ],
            const SizedBox(height: Space.lg),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(after == null ? s.providerRemoveEdition : s.apply),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.cancel),
            ),
          ],
        );
      },
    ),
  );
  if (approved != true || !context.mounted) return null;
  if (!current()) throw const ProviderLinkFailure(ProviderLinkIssue.stale);
  return review.apply();
}
