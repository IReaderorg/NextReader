import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart' show LoadingSpinner;
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../reader/presentation/source_illustrated_action.dart';
import '../../video/presentation/source_video_action.dart';
import '../domain/saved_media.dart';
import '../domain/source.dart';
import '../domain/use_cases.dart';
import 'saved_media_access.dart';
import 'shared.dart' show SourceBody, SourceMessage, sourceMessage;
import 'source_attachments.dart';

/// Only unlinked titles without a usable text catalog reach this action.
/// The local review decides eligibility independently of the text request.
class SavedMediaAction extends StatelessWidget {
  const SavedMediaAction({
    super.key,
    required this.match,
    required this.visit,
    required this.fromSearch,
    required this.busy,
    required this.onSearch,
    this.onMembership,
  });

  final BookMatch match;
  final CatalogVisit visit;
  final bool fromSearch, busy;
  final VoidCallback onSearch;
  final ValueChanged<bool>? onMembership;

  bool _live(SavedMediaAccess access) =>
      identical(visit.source, match.source) &&
      identical(
        access.sourceFor(match.source.id, match.book.url),
        match.source,
      );

  @override
  Widget build(BuildContext context) {
    final access = savedMediaAccess(context);
    if (access == null || !_live(access)) return const SizedBox.shrink();
    return StreamBuilder<void>(
      stream: access.registry.changes,
      builder: (_, _) => _live(access)
          ? _SaveButton(
              key: ValueKey((access, visit)),
              action: this,
              access: access,
            )
          : const SizedBox.shrink(),
    );
  }
}

class _SaveButton extends StatefulWidget {
  const _SaveButton({super.key, required this.action, required this.access});
  final SavedMediaAction action;
  final SavedMediaAccess access;

  @override
  State<_SaveButton> createState() => _SaveButtonState();
}

class _SaveButtonState extends State<_SaveButton> {
  Future<SavedMediaReview?>? _review;
  bool _saving = false, _saved = false;

  bool get _active => mounted && widget.action._live(widget.access);
  bool get _needsSearch =>
      !widget.action.fromSearch && widget.access.reading.onlyUpdateOnFinding;

  Future<SavedMediaReview?> _load() async {
    final match = widget.action.match;
    final value = await widget.access.store.reviewMedia(
      match.source,
      match.book.url,
    );
    if (!_active) return null;
    _saved = value?.savedId != null;
    widget.action.onMembership?.call(_saved);
    return value;
  }

  /// Bind the visible candidate to this confirmation. A return from another
  /// route, replacement installation, hidden cover or new session invalidates
  /// it without affecting the separate membership decision.
  Future<void> Function(SavedMedia)? _artwork(
    BookMatch match,
    bool Function() approved,
  ) {
    final access = widget.access;
    final Object store = access.store;
    if (store is! SavedMediaArtwork ||
        access.security.hideArtwork ||
        access.security.busy ||
        !approved() ||
        context.getInheritedWidgetOfExactType<DownloadScope>() == null) {
      return null;
    }
    final downloads = DownloadScope.of(context);
    final covers = downloads.covers;
    if (covers == null || !identical(downloads.registry, access.registry)) {
      return null;
    }
    final source = match.source;
    final book = match.book.url;
    final image = covers.imageFor(source, book);
    if (image == null) return null;
    final revision = covers.sessionRevision(source);
    final art = access.security.artRevision;
    bool current() =>
        approved() &&
        access.current &&
        widget.access == access &&
        !access.security.hideArtwork &&
        !access.security.busy &&
        access.security.artRevision == art &&
        identical(widget.action.match.source, source) &&
        widget.action.match.book.url == book &&
        identical(DownloadScope.of(context), downloads) &&
        covers.sessionRevision(source) == revision &&
        covers.imageFor(source, book) == image;
    return (row) async {
      try {
        if (!current()) return;
        await store.cacheSavedMediaArtwork(
          source,
          row,
          image,
          approved: current,
        );
      } catch (_) {
        // The title is saved. A cache miss or failed optional write is final.
      }
    };
  }

  Future<void> _act(SavedMediaReview review) async {
    if (!_active || _saving || widget.action.busy) return;
    if (_saved) {
      await SavedMediaShelf.open(context);
      if (_active) setState(() => _review = null);
      return;
    }
    if (_needsSearch) {
      widget.action.onSearch();
      return;
    }
    final route = ModalRoute.of(context);
    final match = widget.action.match;
    bool approved() =>
        _active &&
        !_needsSearch &&
        route?.isCurrent == true &&
        !widget.action.busy;
    setState(() => _saving = true);
    try {
      // A regular library link may have appeared since details opened.
      await widget.action.visit.confirm(null);
      if (!approved()) return;
      Future<void> Function(SavedMedia)? artwork;
      try {
        artwork = _artwork(match, approved);
      } catch (_) {
        // Artwork preparation is optional even if a scope has been detached.
      }
      final saved = await widget.access.store.saveMedia(
        match.source,
        match.book.url,
        review,
        approved: approved,
      );
      if (!approved()) return;
      if (saved.sourceId != match.source.id || saved.url != match.book.url) {
        throw const SourceFailure(SourceIssue.changed);
      }
      _saved = true;
      if (artwork != null) unawaited(artwork(saved));
      widget.action.onMembership?.call(true);
      if (mounted && _active && route?.isCurrent == true) {
        notify(context, context.l10n.savedMediaAdded);
      }
    } catch (error) {
      if (mounted && _active && route?.isCurrent == true) {
        notify(context, sourceMessage(context.l10n, error));
        _review = null;
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<SavedMediaReview?>(
    future: _review ??= _load(),
    builder: (context, state) {
      if (state.connectionState != ConnectionState.done || !_active) {
        return const SizedBox.shrink();
      }
      final s = context.l10n;
      if (state.hasError) {
        return OutlinedButton.icon(
          onPressed: widget.action.busy
              ? null
              : () => setState(() => _review = null),
          icon: const Icon(Icons.refresh_rounded),
          label: Text(s.savedMediaRetry),
        );
      }
      final review = state.data;
      if (review == null) return const SizedBox.shrink();
      if (_saving) return const LinearProgressIndicator();
      return FilledButton.tonalIcon(
        onPressed: widget.action.busy ? null : () => _act(review),
        icon: Icon(
          _saved
              ? Icons.video_library_outlined
              : _needsSearch
              ? Icons.search_rounded
              : Icons.bookmark_add_outlined,
        ),
        label: Text(
          _saved
              ? s.savedMediaOpen
              : _needsSearch
              ? s.readerSearchToAdd
              : s.savedMediaSave,
        ),
      );
    },
  );
}

class SavedMediaShelf extends StatelessWidget {
  const SavedMediaShelf({super.key});

  static bool available(BuildContext context, {bool watchReading = true}) =>
      savedMediaAccess(context, watchReading: watchReading) != null;

  /// The Library overview shares the normal reader and playback approvals.
  /// Removal stays on the full shelf with its own fresh-page revision check.
  static Future<void> openItem(BuildContext context, SavedMedia item) async {
    final access = savedMediaAccess(context, watchReading: false);
    if (access == null || !access.current) return;
    final route = ModalRoute.of(context);
    try {
      await access.registry.load();
    } catch (_) {
      // Keep the existing missing-source explanation available offline.
    }
    if (!context.mounted ||
        !access.current ||
        route?.isCurrent != true ||
        savedMediaAccess(context, watchReading: false) != access) {
      return;
    }
    await _actions(
      context,
      access,
      item,
      access.sourceFor(item.sourceId, item.url),
      allowRemoval: false,
    );
  }

  static Future<void> open(BuildContext context) async {
    if (!available(context, watchReading: false)) return;
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => const SavedMediaShelf()));
  }

  @override
  Widget build(BuildContext context) {
    final access = savedMediaAccess(context);
    if (access == null) {
      return Scaffold(
        appBar: AppBar(title: Text(context.l10n.savedMediaTitle)),
        body: Center(child: SourceMessage(context.l10n.savedMediaPrivate)),
      );
    }
    return _Shelf(key: ValueKey(access), access: access);
  }
}

class _Shelf extends StatefulWidget {
  const _Shelf({required super.key, required this.access});
  final SavedMediaAccess access;

  @override
  State<_Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<_Shelf> {
  final _input = TextEditingController();
  final _before = <int?>[null];
  Future<SavedMediaPage>? _page;
  Timer? _timer;
  String _query = '';
  bool _searching = false, _removing = false;

  @override
  void dispose() {
    _timer?.cancel();
    _input.dispose();
    super.dispose();
  }

  Future<SavedMediaPage> _load() async {
    final access = widget.access;
    final query = _query;
    final before = _before.last;
    try {
      await access.registry.load();
    } catch (_) {
      // Saved titles remain available independently of the installed sources.
    }
    if (!mounted || !access.current) {
      throw const SourceFailure(SourceIssue.locked);
    }
    return access.store.savedMedia(query: query, before: before);
  }

  void _reload() => setState(() => _page = null);

  void _find(String value) {
    _timer?.cancel();
    if (_query == value) return;
    _query = value;
    _before.length = 1;
    _reload();
  }

  void _closeSearch() {
    _input.clear();
    _find('');
    setState(() => _searching = false);
  }

  Future<void> _select(SavedMedia item) async {
    final access = widget.access;
    if (!access.current || _removing) return;
    if (_input.text != _query) {
      _find(_input.text);
      return;
    }
    FocusScope.of(context).unfocus();
    final page = _page;
    final route = ModalRoute.of(context);
    final source = access.sourceFor(item.sourceId, item.url);
    bool active() =>
        mounted &&
        access.current &&
        route?.isCurrent == true &&
        identical(page, _page);
    bool approved() =>
        active() &&
        identical(access.sourceFor(item.sourceId, item.url), source);
    final remove = await _actions(context, access, item, source);
    if (!active()) return;
    if (remove != true) {
      _reload();
      return;
    }
    setState(() => _removing = true);
    try {
      // Reading or bookmarking under the open sheet can change the position
      // revision. Bind confirmation to a fresh copy without widening identity.
      final latest = await _load();
      if (!mounted || !active()) return;
      final selected = latest.items
          .where((row) => row.id == item.id)
          .singleOrNull;
      if (selected == null ||
          selected.sourceId != item.sourceId ||
          selected.url != item.url ||
          selected.kind != item.kind ||
          !approved()) {
        throw const SourceFailure(SourceIssue.changed);
      }
      final s = context.l10n;
      final confirmed = await confirmReaderAction(
        context,
        s.savedMediaRemove,
        s.savedMediaConfirm(selected.title),
        action: s.savedMediaRemove,
      );
      if (!confirmed || !approved()) return;
      await access.store.removeMedia(selected, approved: approved);
      if (!mounted || !active()) return;
      if (latest.items.length == 1 && _before.length > 1) _before.removeLast();
      notify(context, context.l10n.savedMediaRemoved);
    } catch (error) {
      if (mounted && active()) {
        notify(context, sourceMessage(context.l10n, error));
      }
    } finally {
      if (mounted) {
        setState(() => _removing = false);
        if (active()) _reload();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return PopScope(
      canPop: !_searching && !_removing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_removing) _closeSearch();
      },
      child: Scaffold(
        body: SourceBody(
          child: Column(
            children: [
              IgnorePointer(
                ignoring: _removing,
                child: HomeToolbar(
                  s.savedMediaTitle,
                  leading: const BackButton(),
                  controller: _input,
                  hint: s.savedMediaSearch,
                  onClose: _searching ? _closeSearch : null,
                  onClear: () {
                    _input.clear();
                    _find('');
                  },
                  onSubmit: _find,
                  onSearch: (value) {
                    _timer?.cancel();
                    _timer = Timer(
                      const Duration(milliseconds: 220),
                      () => _find(value),
                    );
                  },
                  actions: [
                    IconButton(
                      tooltip: s.search,
                      icon: const Icon(Icons.search_rounded),
                      onPressed: () => setState(() => _searching = true),
                    ),
                    IconButton(
                      tooltip: s.refresh,
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: _reload,
                    ),
                  ],
                ),
              ),
              if (_removing) const LinearProgressIndicator(),
              Expanded(
                child: FutureBuilder<SavedMediaPage>(
                  future: _page ??= _load(),
                  builder: (context, state) {
                    if (state.connectionState != ConnectionState.done) {
                      return const Center(child: LoadingSpinner.page());
                    }
                    if (state.hasError) {
                      return Center(
                        child: SourceMessage(
                          s.savedMediaFailed,
                          retry: _reload,
                        ),
                      );
                    }
                    final page = state.requireData;
                    if (page.items.isEmpty && _before.length == 1) {
                      return EmptyPanel(
                        icon: Icons.video_library_outlined,
                        title: _query.isEmpty
                            ? s.savedMediaEmpty
                            : s.savedMediaNoResults,
                        message: _query.isEmpty
                            ? s.savedMediaHint
                            : s.savedMediaTrySearch,
                      );
                    }
                    return StreamBuilder<void>(
                      stream: widget.access.registry.changes,
                      builder: (_, _) => _results(page),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _results(SavedMediaPage page) {
    final s = context.l10n;
    final paging = page.hasMore || _before.length > 1;
    return ListView.builder(
      key: PageStorageKey(('saved-media', _before.last)),
      padding: Space.sheet,
      itemCount: page.items.length + (paging ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == page.items.length) {
          return Row(
            children: [
              IconButton(
                tooltip: s.imageReaderPrevious,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: _removing || _before.length == 1
                    ? null
                    : () {
                        _before.removeLast();
                        _reload();
                      },
              ),
              Expanded(
                child: Text(
                  s.savedMediaPage(_before.length),
                  textAlign: TextAlign.center,
                ),
              ),
              IconButton(
                tooltip: s.nextPage,
                icon: const Icon(Icons.arrow_forward_rounded),
                onPressed: _removing || !page.hasMore || page.items.isEmpty
                    ? null
                    : () {
                        _before.add(page.items.last.id);
                        _reload();
                      },
              ),
            ],
          );
        }
        final item = page.items[index];
        final source = widget.access.sourceFor(item.sourceId, item.url);
        final (icon, kind) = savedMediaKind(s, item.kind);
        return ListTile(
          key: ValueKey(item.id),
          contentPadding: EdgeInsets.zero,
          leading: Icon(icon),
          title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [
              kind,
              source?.name ?? s.savedMediaUnavailable,
              if (item.hasPosition) s.savedMediaPosition,
            ].join(' · '),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: _removing ? null : () => _select(item),
        );
      },
    );
  }
}

/// Resolve only the chosen title, keeping this sheet mounted underneath the
/// existing readers and their separate access and download approvals.
Future<bool?> _actions(
  BuildContext context,
  SavedMediaAccess access,
  SavedMedia item,
  Source? source, {
  bool allowRemoval = true,
}) {
  Future<SavedMediaReview?>? request;
  return sheet<bool>(
    context,
    StreamBuilder<void>(
      stream: access.registry.changes,
      builder: (context, _) {
        final s = context.l10n;
        if (savedMediaAccess(context) != access) {
          return SourceMessage(
            s.savedMediaPrivate,
            action: TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.close),
            ),
          );
        }
        final live = access.sourceFor(item.sourceId, item.url);
        final (_, kind) = savedMediaKind(s, item.kind);
        return SingleChildScrollView(
          padding: Space.sheet,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(item.title, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: Space.xs),
              Text(
                [
                  kind,
                  if (source != null && identical(source, live)) source.name,
                ].join(' · '),
              ),
              const SizedBox(height: Space.md),
              if (source == null || !identical(source, live))
                Text(s.savedMediaMissing)
              else
                FutureBuilder<SavedMediaReview?>(
                  future: request ??= access.store.reviewMedia(
                    source,
                    item.url,
                  ),
                  builder: (context, state) {
                    if (state.connectionState != ConnectionState.done) {
                      return const LinearProgressIndicator();
                    }
                    if (state.data?.savedId != item.id ||
                        !identical(
                          source,
                          access.sourceFor(item.sourceId, item.url),
                        )) {
                      return Text(s.savedMediaMissing);
                    }
                    final BookMatch match = (
                      source: source,
                      book: (title: item.title, author: '', url: item.url),
                    );
                    return Column(
                      children: [
                        SourceVideoAction.forSource(match: match),
                        SourceIllustratedAction.forSource(match: match),
                        SourceAttachmentAction.forSource(match: match),
                      ],
                    );
                  },
                ),
              const Divider(),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                children: [
                  if (allowRemoval)
                    TextButton.icon(
                      onPressed: () => Navigator.pop(context, true),
                      icon: const Icon(Icons.bookmark_remove_outlined),
                      label: Text(s.savedMediaRemove),
                    ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(s.close),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  );
}
