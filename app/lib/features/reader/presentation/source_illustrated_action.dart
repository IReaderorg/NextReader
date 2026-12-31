import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart'
    show ChapterBody, ReaderPaper, ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart' show LoadingSpinner;
import '../../../design/reading_bottom_bar.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../downloads/domain/linked_library.dart';
import '../../downloads/domain/source_library.dart' show ReaderDownload;
import '../../downloads/download_actions.dart' show DownloadMessages;
import '../../downloads/download_services.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/chapter_drawer.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';
import '../../sources/domain/source_illustrations.dart';
import '../../sources/domain/use_cases.dart';
import '../../sources/presentation/book_web_page.dart' show showBookWebPage;
import '../../sources/presentation/shared.dart' show SourceIssueLabel;
import '../../sources/presentation/source_attachments.dart'
    show saveIllustratedChapter;
import '../../sources/presentation/source_recovery.dart';
import '../display.dart';
import '../domain/reader_options.dart';
import 'chapter_illustrations.dart';
import 'image_page_jump.dart';
import 'image_viewer.dart' hide ImagePageJump;
import 'reader_lifecycle.dart';
import 'reader_load_view.dart';
import 'reader_navigation.dart' show ReaderTouchSurface;
import 'reader_site.dart';
import 'volume_keys.dart';

part 'illustrated_online_reader.dart';
part 'illustrated_selection.dart';
part 'illustrated_lookup_review.dart';
part 'illustrated_story.dart';

class SourceIllustratedAction extends StatefulWidget {
  SourceIllustratedAction({
    super.key,
    required LinkedBookReference link,
    required this.bookContext,
    this.bookId,
    this.onOpenChapter,
  }) : id = link.sourceId,
       book = link.book,
       revision = link.revision,
       expected = null;

  SourceIllustratedAction.forSource({
    super.key,
    required BookMatch match,
    this.onOpenChapter,
  }) : id = match.source.id,
       book = match.book,
       expected = match.source,
       bookId = null,
       revision = null,
       bookContext = null;

  final String id;
  final RemoteBook book;
  final Source? expected;
  final BuildContext? bookContext;
  final int? bookId;
  final int? revision;
  final VoidCallback? onOpenChapter;

  @override
  State<SourceIllustratedAction> createState() =>
      _SourceIllustratedActionState();
}

bool _sameSourceInstall(Source a, Source b) =>
    identical(a, b) ||
    (a.id == b.id &&
        a.sha256 == b.sha256 &&
        a.version == b.version &&
        a.adult == b.adult);

class _IllustratedBook {
  const _IllustratedBook({
    required this.registry,
    required this.backend,
    required this.source,
    required this.book,
    required this.index,
    required this.bookId,
  });

  final SourceRegistry registry;
  final IllustratedSource backend;
  final Source source;
  final RemoteBook book;
  final IllustratedIndex index;
  final int? bookId;

  IllustratedLookup? get lookup {
    final Object candidate = backend;
    return candidate is IllustratedLookup ? candidate : null;
  }

  bool get authorized {
    final entry = registry.find(source.id);
    return entry != null &&
        entry.enabled &&
        registry.allows(source.adult) &&
        _sameSourceInstall(entry.source, source);
  }

  void close(IllustratedPlan? plan) {
    if (plan == null) return;
    // A concurrent uninstall or expiry may have invalidated it already.
    // Revocation and dropping stale UI results never wait on the bridge.
    unawaited(
      backend
          .closeIllustratedPlan(source, book.url, plan)
          .catchError((Object _) {}),
    );
  }

  void closeIndex(IllustratedIndex? resolved) {
    final provider = lookup;
    if (provider == null || resolved == null || resolved.token == null) return;
    unawaited(
      Future<void>.sync(
        () => provider.closeIllustratedIndex(source, book.url, resolved),
      ).catchError((Object _) {}),
    );
  }
}

IllustratedIndex _snapshotIndex(IllustratedIndex index) => (
  chapters: List<IllustratedChapter>.unmodifiable(index.chapters),
  origins: List<String>.unmodifiable(index.origins),
  token: index.token,
);

Future<_IllustratedBook?> _loadIllustrations(
  SourceRegistry? registry,
  String id,
  RemoteBook book,
  int? bookId,
  Source? expected,
  bool Function() current,
  bool canOpenChapter,
) async {
  final Object? backend = registry?.repository;
  if (registry == null || backend is! IllustratedSource) return null;
  await registry.load();
  if (!current()) return null;
  final entry = registry.find(id);
  if (entry == null ||
      !entry.enabled ||
      entry.source.sha256.isEmpty ||
      (expected != null && !_sameSourceInstall(entry.source, expected)) ||
      !entry.source.sameOrigin(book.url)) {
    return null;
  }
  if (canOpenChapter &&
      entry.source.illustratedOnly &&
      backend is SelectedIllustratedSource) {
    return _chapterOwner(registry, entry.source, book, bookId);
  }
  if (entry.source.adult || !entry.source.mayHaveContent) return null;
  // This is a local metadata query. No image origin is approved by a book
  // link, catalog record or source manifest.
  final Object candidate = backend;
  final IllustratedIndex index = candidate is IllustratedLookup
      ? _snapshotIndex(await candidate.illustratedIndex(entry.source, book.url))
      : (
          chapters: await backend.illustratedChapters(entry.source, book.url),
          origins: const <String>[],
          token: null,
        );
  if (!current()) {
    return null;
  }
  final latest = registry.find(entry.source.id);
  if (latest == null ||
      !latest.enabled ||
      !_sameSourceInstall(latest.source, entry.source)) {
    return null;
  }
  final token = index.token;
  if (token == null && index.chapters.isEmpty) return null;
  if (token != null &&
      (token.isEmpty || index.origins.isEmpty || index.chapters.isNotEmpty)) {
    throw const SourceFailure(SourceIssue.invalidResponse);
  }
  return _IllustratedBook(
    registry: registry,
    backend: backend,
    source: entry.source,
    book: book,
    index: index,
    bookId: bookId,
  );
}

class _SourceIllustratedActionState extends State<SourceIllustratedAction> {
  StreamSubscription<void>? _changes;
  SourceRegistry? _registry;
  late Future<_IllustratedBook?> _selection;
  int _revision = 0;
  int? _opening;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(SourceIllustratedAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.id != oldWidget.id ||
        widget.bookId != oldWidget.bookId ||
        widget.revision != oldWidget.revision ||
        (widget.onOpenChapter == null) != (oldWidget.onOpenChapter == null) ||
        widget.book != oldWidget.book ||
        !identical(widget.expected, oldWidget.expected) ||
        widget.bookContext != oldWidget.bookContext) {
      _subscribe();
    }
  }

  void _subscribe() {
    _changes?.cancel();
    final owner = widget.bookContext ?? context;
    final registry = _registry = owner.mounted
        ? owner
              .getInheritedWidgetOfExactType<DownloadScope>()
              ?.downloads
              .registry
        : null;
    _selection = _load(registry, ++_revision);
    _changes = registry?.changes.listen((_) {
      if (!mounted || !identical(registry, _registry)) return;
      setState(() {
        _selection = _load(registry, ++_revision);
      });
    });
  }

  Future<_IllustratedBook?> _load(SourceRegistry? registry, int revision) =>
      _loadIllustrations(
        registry,
        widget.id,
        widget.book,
        widget.bookId,
        widget.expected,
        () => mounted && revision == _revision,
        widget.onOpenChapter != null,
      );

  @override
  void dispose() {
    _changes?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_IllustratedBook?>(
    future: _selection,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return const SizedBox.shrink();
      }
      final direct =
          snapshot.data?.source.illustratedOnly == true &&
          snapshot.data?.backend is SelectedIllustratedSource &&
          widget.onOpenChapter != null;
      final title = direct
          ? context.l10n.imageReaderOpen
          : context.l10n.imageReaderOnline;
      if (snapshot.error case final error?) {
        final issue = SourceFailure.reason(error);
        if (issue == SourceIssue.cancelled ||
            issue == SourceIssue.unsupportedFormat ||
            issue == SourceIssue.permissionDenied) {
          return const SizedBox.shrink();
        }
        return SourceRecovery(
          name: title,
          issue: issue,
          source: widget.expected ?? _registry?.find(widget.id)?.source,
          registry: _registry,
          retry: () => setState(_subscribe),
        );
      }
      final selection = snapshot.data;
      if (selection == null || !selection.authorized) {
        return const SizedBox.shrink();
      }
      // Capture the generation that rendered this action. A registry change
      // can replace the future before Flutter rebuilds the old tile.
      final generation = _revision;
      Future<void> open() async {
        if (!mounted ||
            !context.mounted ||
            generation != _revision ||
            _opening == generation) {
          return;
        }
        final owner = widget.bookContext ?? context;
        if (!owner.mounted) return;
        final route = ModalRoute.of(context);
        final destination = ModalRoute.of(owner);
        final security = SecurityScope.maybeOf(context);
        final session = security?.coverSession;
        final settings = ReadingScope.maybeOf(owner);
        final private = settings?.incognito;
        final downloads = owner
            .getInheritedWidgetOfExactType<DownloadScope>()
            ?.downloads;
        if (downloads == null ||
            !identical(downloads.registry, selection.registry)) {
          return;
        }
        bool current() =>
            mounted &&
            context.mounted &&
            owner.mounted &&
            generation == _revision &&
            route?.isCurrent == true &&
            destination?.isActive == true &&
            readerInForeground &&
            identical(security, SecurityScope.maybeOf(context)) &&
            security?.sealed != true &&
            security?.busy != true &&
            security?.coverSession == session &&
            identical(ReadingScope.maybeOf(owner), settings) &&
            settings?.incognito == private &&
            identical(
              downloads,
              owner.getInheritedWidgetOfExactType<DownloadScope>()?.downloads,
            ) &&
            selection.authorized;
        if (!current() ||
            selection.source.adult && security?.session.adultLocked == true) {
          return;
        }
        if (direct) {
          widget.onOpenChapter!();
          return;
        }
        _opening = generation;
        try {
          if (widget.revision case final revision?) {
            final CatalogLink? mapping;
            try {
              mapping = await downloads.library.linkedCatalog(
                selection.source.id,
                selection.book.url,
              );
            } catch (_) {
              if (context.mounted && current()) {
                notify(context, context.l10n.shelfLoadFailed);
              }
              return;
            }
            if (!context.mounted || !current()) return;
            if (mapping == null ||
                mapping.revision != revision ||
                widget.bookId != null && mapping.book.id != widget.bookId) {
              notify(context, context.l10n.downloadChanged);
              return;
            }
          }
          if (widget.bookContext != null) Navigator.pop(context);
          if (!owner.mounted ||
              destination?.isCurrent != true ||
              !selection.authorized) {
            return;
          }
          await Navigator.of(owner).push<void>(
            MaterialPageRoute(
              builder: (_) => _IllustratedOnlineReader(selection),
            ),
          );
        } finally {
          if (_opening == generation) _opening = null;
        }
      }

      if (widget.bookContext != null) {
        return ActionTile(
          icon: Icons.photo_library_outlined,
          title: title,
          onTap: open,
        );
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, Space.target),
            ),
            onPressed: open,
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(title),
          ),
        ),
      );
    },
  );
}
