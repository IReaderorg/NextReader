import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/motion.dart' show LoadingSpinner;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../../downloads/domain/linked_library.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart' show DownloadScope;
import '../../migration/domain/migration.dart' show MigrationRow;
import '../../migration/presentation/migration_dialog.dart' show showMigration;
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart'
    show Source, SourceIssue, SourceFailure, sourceUrl;
import '../../sources/domain/use_cases.dart' show BookMatch;
import '../../sources/presentation/details_page.dart' show DetailsPage;
import '../../sources/presentation/shared.dart'
    show SourceIssueLabel, sourceAccess;
import '../domain/library.dart';
import '../domain/provider_links.dart';
import '../domain/shelf/shelf_queries.dart';
import '../domain/shelf/shelf_view.dart';
import 'book_lookup.dart';
import 'chapter_actions/chapter_view.dart' show ChapterSearch;
import 'open_library_book.dart';

part 'provider_links_editor.dart';
part 'provider_identity.dart';
part 'provider_recovery_page.dart';
part 'provider_online_page.dart';
part 'provider_navigation.dart';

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

enum _Action { open, switchProvider, edit, prefer, recover, remove }

const _recoverableKinds = {
  'novel',
  'book',
  'text',
  'manga',
  'manhwa',
  'manhua',
  'comic',
  'webtoon',
};

class _ProviderLinksPageState extends State<ProviderLinksPage> {
  ProviderState? _state;
  ActiveBookLink? _active;
  Map<int, Book> _books = const {};
  List<ProviderEdition> _ordered = const [];
  Map<String, ProviderTarget> _links = const {};
  bool _targetsFailed = false;
  ProviderLinkIssue? _error;
  bool _busy = false;
  bool _sourcesFailed = false;
  bool _localOnly = false;
  bool _resolving = false;
  int _recoveryRequest = 0;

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
      if (state.bookId != widget.book.id) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
      final active = (await widget.library.bookLinks(widget.book.id)).active;
      if (!mounted) return;
      var ordered = state.editions;
      Map<String, ProviderTarget> links = const {};
      var targetsFailed = false;
      final Object resolver = widget.repository;
      if (resolver is ProviderTargetRepository && state.editions.isNotEmpty) {
        try {
          final targets = await resolver.targets(state);
          if (!mounted) return;
          final editions = {for (final row in state.editions) row.key: row};
          final byKey = {for (final row in targets) row.key: row};
          if (targets.length != state.editions.length ||
              byKey.length != targets.length ||
              !editions.keys.every(byKey.containsKey)) {
            throw const ProviderLinkFailure(ProviderLinkIssue.stale);
          }
          // Keep the original edition instances for the review transaction.
          ordered = [for (final row in targets) editions[row.key]!];
          links = byKey;
        } catch (_) {
          // Editing and unlinking must remain possible for unresolved links.
          targetsFailed = true;
        }
      }
      if (!mounted) return;
      final ids = <int>{
        widget.book.id,
        for (final item in state.editions) ?item.localBookId,
        for (final target in links.values) ?target.localBookId,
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
        _links = links;
        _ordered = ordered;
        _targetsFailed = targetsFailed;
        _books = {for (final book in books) book.id: book};
        if (_localOnly &&
            (!_ordered.any(_localRecovery) || _ordered.every(_localRecovery))) {
          _localOnly = false;
        }
      });
    } catch (error) {
      if (mounted) setState(() => _error = ProviderLinkFailure.reason(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _canRecover(ProviderEdition item) {
    final target = _links[item.key];
    if (_targetsFailed ||
        target?.ambiguous == true ||
        target?.active == true ||
        widget.repository is! ProviderRecoveryRepository ||
        (!widget.canMigrate && _active == null) ||
        !_recoverableKinds.contains(item.kind)) {
      return false;
    }
    final id = target?.localBookId ?? item.localBookId;
    if (id != null) return id != widget.book.id && _books.containsKey(id);
    final active = _active;
    if (active == null || item.sourceId != active.sourceId) return true;
    final url = active.book.url.toString();
    return url != item.bookUrl && !item.aliases.contains(url);
  }

  bool _localRecovery(ProviderEdition item) =>
      (_links[item.key]?.localBookId ?? item.localBookId) != null &&
      _canRecover(item);

  void _cancelResolution() {
    if (!_resolving) return;
    setState(() {
      _recoveryRequest++;
      _resolving = false;
      _busy = false;
    });
  }

  Future<void> _recover(ProviderEdition item) async {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final request = _recoveryRequest;
    final state = _state;
    final owner = widget;
    bool current() =>
        mounted &&
        request == _recoveryRequest &&
        identical(state, _state) &&
        owner.book.id == widget.book.id &&
        identical(owner.library, widget.library) &&
        identical(owner.repository, widget.repository) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        ModalRoute.of(context)?.isCurrent == true;
    if (!current() || state == null) return;
    final id = item.sourceId;
    final target = _links[item.key];
    if (target != null) {
      await _requireTarget(widget, state, item, target, current);
      if (!mounted || !current()) return;
    } else {
      final latest = await owner.repository.load(state.bookId);
      if (!mounted || !current()) return;
      final edition = latest.editions
          .where((e) => e.key == item.key)
          .singleOrNull;
      if (latest.bookId != state.bookId ||
          latest.workKey != state.workKey ||
          latest.revision != state.revision ||
          edition == null ||
          edition.localBookId != item.localBookId ||
          edition.sourceId != item.sourceId ||
          edition.bookUrl != item.bookUrl ||
          edition.kind != item.kind ||
          !listEquals(edition.aliases, item.aliases)) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
    }
    var localId = target?.localBookId ?? item.localBookId;
    if (target == null && localId == null && id != null) {
      // The same reviewed edition can already be present under an old URL.
      for (final address in [
        if (item.bookUrl != null) item.bookUrl!,
        ...item.aliases,
      ]) {
        final uri = Uri.tryParse(address);
        if (uri == null ||
            (uri.scheme != 'https' && uri.scheme != 'http') ||
            !uri.hasAuthority) {
          continue;
        }
        final existing = await widget.library.linkedCatalog(id, uri);
        if (!current()) return;
        if (existing != null) {
          localId = existing.book.id;
          break;
        }
      }
    }
    if (!mounted || !current()) return;
    setState(() => _resolving = false);
    final repository = widget.repository;
    final providerBookId = localId;
    if (providerBookId != null) {
      if (providerBookId == widget.book.id) {
        throw const ProviderLinkFailure(ProviderLinkIssue.stale);
      }
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _ProviderRecoveryPage(
            owner: widget,
            edition: item,
            providerBookId: providerBookId,
            repository: repository as ProviderRecoveryRepository,
          ),
        ),
      );
      return;
    }
    final entry = id == null ? null : widget.registry.find(id);
    final uri = Uri.tryParse(item.bookUrl ?? '');
    if (repository is! ProviderOnlineRepository ||
        _active == null ||
        entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        entry.source.sha256.isEmpty ||
        uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        !uri.hasAuthority) {
      notify(context, context.l10n.providerRecoverUnavailable);
      return;
    }
    if (widget.settings.incognito) {
      notify(context, context.l10n.sourceAccessPrivate);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _ProviderOnlinePage(
          owner: widget,
          edition: item,
          source: entry.source,
          repository: repository as ProviderOnlineRepository,
        ),
      ),
    );
  }

  Future<void> _change(_Action action, [ProviderEdition? item]) async {
    final state = _state;
    if (_busy ||
        state == null ||
        ModalRoute.of(context)?.isCurrent != true ||
        state.bookId != widget.book.id ||
        (item != null && !state.editions.any((e) => identical(e, item)))) {
      return;
    }
    final request = _recoveryRequest;
    ProviderState? saved;
    setState(() {
      _busy = true;
      _resolving = action == _Action.recover;
    });
    try {
      if (action == _Action.open || action == _Action.switchProvider) {
        final target = _links[item?.key];
        if (item == null || target == null || target.ambiguous) return;
        await _visitProvider(
          context,
          owner: widget,
          state: state,
          item: item,
          target: target,
          book: _books[widget.book.id] ?? widget.book,
          link: _active,
          switchProvider: action == _Action.switchProvider,
        );
      } else if (action == _Action.recover && item != null) {
        if (!_canRecover(item)) return;
        await _recover(item);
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
          action == _Action.remove
              ? null
              : item.withPreference(!item.preferred),
          _books,
        );
      }
    } catch (error) {
      if (mounted &&
          request == _recoveryRequest &&
          ModalRoute.of(context)?.isCurrent == true) {
        final s = context.l10n;
        notify(
          context,
          error is SourceFailure ? error.issue.label(s) : _issue(s, error),
        );
      }
    } finally {
      if (mounted && request == _recoveryRequest) {
        setState(() {
          _resolving = false;
          _busy = false;
        });
      }
    }
    if (!mounted ||
        request != _recoveryRequest ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (saved != null) notify(context, context.l10n.providerSaved);
    if (saved != null ||
        action == _Action.edit ||
        action == _Action.recover ||
        action == _Action.open ||
        action == _Action.switchProvider) {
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
          if (_resolving)
            IconButton(
              tooltip: s.cancel,
              onPressed: _cancelResolution,
              icon: const Icon(Icons.close_rounded),
            )
          else ...[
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
                ? const Center(child: LoadingSpinner.page())
                : StreamBuilder<void>(
                    stream: widget.registry.changes,
                    builder: (_, _) => ListenableBuilder(
                      listenable: widget.settings,
                      builder: (_, _) => _content(context, state),
                    ),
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
    final online =
        !_sourcesFailed &&
        !widget.settings.incognito &&
        _providerService(context, widget) != null;
    final localEditions = _ordered
        .where(_localRecovery)
        .toList(growable: false);
    final editions = _localOnly ? localEditions : _ordered;
    return ListView.builder(
      padding: Space.sheet,
      itemCount: editions.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  s.bookFlowLibraryBook(book.id, book.title),
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: Space.sm),
              Text(s.providerLinksHint),
              if (_sourcesFailed) Text(s.sourceHubLoadFailed),
              if (_targetsFailed) Text(s.providerTargetsFailed),
              if (activeId != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.public_rounded),
                  title: Text(s.providerCurrent),
                  subtitle: Text(
                    active == null
                        ? s.providerMissing
                        : [
                            active.source.name,
                            if (!active.enabled) s.disabled,
                          ].join(' · '),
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
                      onPressed: _busy
                          ? null
                          : () => Navigator.pop(context, true),
                      icon: const Icon(Icons.swap_horiz_rounded),
                      label: Text(s.migrate),
                    ),
                  if (localEditions.isNotEmpty &&
                      localEditions.length < _ordered.length)
                    FilterChip(
                      label: Text(
                        s.bookFlowRecoveryEditions(localEditions.length),
                      ),
                      selected: _localOnly,
                      onSelected: _busy
                          ? null
                          : (value) => setState(() => _localOnly = value),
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
        final item = editions[index - 1];
        final target = _links[item.key];
        final local = target?.localBookId ?? item.localBookId;
        final recoverLocal = _localRecovery(item);
        final source = widget.registry.find(item.sourceId ?? '');
        final remote = online && _providerMatch(item, source) != null;
        final open =
            target != null &&
            !target.ambiguous &&
            !target.active &&
            local != widget.book.id &&
            (local == null ? remote : _books.containsKey(local));
        // A reviewed domain move can resolve to the current saved book by
        // alias while offering a different canonical address for migration.
        final move =
            target != null &&
            !target.ambiguous &&
            target.canSwitch &&
            widget.canMigrate &&
            remote;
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
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                [
                  _summary(s, item),
                  if (target?.ambiguous == true)
                    s.providerAmbiguous
                  else if (target != null && target.active && !target.canSwitch)
                    s.providerCurrent
                  else if (recoverLocal && local != null)
                    s.bookFlowCopyFrom(
                      s.bookFlowLibraryBook(local, _books[local]!.title),
                    )
                  else if (local != null)
                    [
                      s.providerLocalBook,
                      _books[local]?.title ?? s.shelfBookMissing(local),
                    ].join(' · ')
                  else if (source != null)
                    [
                      source.source.name,
                      if (!source.enabled) s.disabled,
                    ].join(' · ')
                  else
                    s.providerMissing,
                  if (item.externalIds.isNotEmpty)
                    item.externalIds
                        .map((id) => _identifier(s, id))
                        .join('  ·  '),
                ].join('\n'),
              ),
              if (open || move || recoverLocal)
                Wrap(
                  spacing: Space.sm,
                  children: [
                    if (recoverLocal)
                      TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _change(_Action.recover, item),
                        icon: const Icon(Icons.restore_page_outlined),
                        label: Text(s.providerRecover),
                      ),
                    if (open)
                      TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _change(_Action.open, item),
                        icon: Icon(
                          local == null
                              ? Icons.public_rounded
                              : Icons.menu_book_rounded,
                        ),
                        label: Text(
                          local == null ? s.providerOpenOnline : s.open,
                        ),
                      ),
                    if (move)
                      TextButton.icon(
                        onPressed: _busy
                            ? null
                            : () => _change(_Action.switchProvider, item),
                        icon: const Icon(Icons.swap_horiz_rounded),
                        label: Text(s.providerSwitch),
                      ),
                  ],
                ),
            ],
          ),
          onTap: _busy || open || move || recoverLocal
              ? null
              : () => _change(_Action.edit, item),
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
              if (!recoverLocal && _canRecover(item))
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
      subtitle: Text(
        [_kinds(s)[match.kind] ?? match.kind, '#${match.bookId}'].join(' · '),
      ),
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
  final changedTarget =
      sourceId != null &&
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
        Widget details(ProviderEdition item, String label) {
          final local = item.localBookId;
          final provider = owner.registry.find(item.sourceId ?? '');
          return Card.filled(
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(label, style: theme.textTheme.labelLarge),
                  Text(item.title, style: theme.textTheme.titleMedium),
                  Text(_summary(s, item)),
                  const SizedBox(height: Space.sm),
                  if (local != null)
                    Text(
                      [
                        s.providerLocalBook,
                        '#$local',
                        if (books[local] case final book?) book.title,
                      ].join(' · '),
                    )
                  else ...[
                    Text(
                      [
                        provider?.source.name ?? s.providerMissing,
                        if (item.sourceId != null) item.sourceId!,
                      ].join(' · '),
                    ),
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
                    Text(
                      s.providerIdentifiers,
                      style: theme.textTheme.labelLarge,
                    ),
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
            Text(
              s.bookFlowLibraryBook(
                owner.book.id,
                books[owner.book.id]?.title ?? owner.book.title,
              ),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: Space.sm),
            Text(after == null ? s.providerRemoveHint : s.providerLinksHint),
            const SizedBox(height: Space.md),
            if (before != null) details(before, s.bookFlowCurrentEdition),
            if (proposed != null) details(proposed, s.bookFlowProposedEdition),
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
