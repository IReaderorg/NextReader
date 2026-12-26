import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ChapterBody, ReaderPaper, ReadingScope;
import '../../../design/controls.dart';
import '../../../design/reading_bottom_bar.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../downloads/domain/linked_library.dart';
import '../../downloads/download_services.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/chapter_drawer.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/registry.dart';
import '../../sources/domain/source.dart';
import '../../sources/domain/source_illustrations.dart';
import '../../sources/domain/use_cases.dart';
import '../../sources/presentation/shared.dart' show SourceIssueLabel;
import '../../sources/presentation/source_attachments.dart' show saveIllustratedChapter;
import '../display.dart';
import '../domain/reader_options.dart';
import 'chapter_illustrations.dart';
import 'image_viewer.dart';
import 'reader_navigation.dart' show ReaderTouchSurface;
import 'volume_keys.dart';

part 'illustrated_online_reader.dart';
part 'illustrated_lookup_review.dart';
part 'illustrated_story.dart';

class SourceIllustratedAction extends StatefulWidget {
  SourceIllustratedAction({
    super.key,
    required LinkedBookReference link,
    required this.bookContext,
    this.bookId,
  }) : id = link.sourceId,
       book = link.book,
       expected = null;

  SourceIllustratedAction.forSource({super.key, required BookMatch match})
    : id = match.source.id,
      book = match.book,
      expected = match.source,
      bookId = null,
      bookContext = null;

  final String id;
  final RemoteBook book;
  final Source? expected;
  final BuildContext? bookContext;
  final int? bookId;

  @override
  State<SourceIllustratedAction> createState() => _SourceIllustratedActionState();
}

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
    return entry != null && entry.enabled && identical(entry.source, source);
  }

  void close(IllustratedPlan? plan) {
    if (plan == null) return;
    // A concurrent uninstall or expiry may have invalidated it already.
    // Revocation and dropping stale UI results never wait on the bridge.
    unawaited(backend.closeIllustratedPlan(source, book.url, plan).catchError(
      (Object _) {},
    ));
  }

  void closeIndex(IllustratedIndex? resolved) {
    final provider = lookup;
    if (provider == null || resolved == null || resolved.token == null) return;
    unawaited(Future<void>.sync(
      () => provider.closeIllustratedIndex(source, book.url, resolved),
    ).catchError((Object _) {}));
  }
}

IllustratedIndex _snapshotIndex(IllustratedIndex index) => (
  chapters: List<IllustratedChapter>.unmodifiable(index.chapters),
  origins: List<String>.unmodifiable(index.origins),
  token: index.token,
);

class _SourceIllustratedActionState extends State<SourceIllustratedAction> {
  StreamSubscription<void>? _changes;
  late Future<_IllustratedBook?> _selection;
  int _revision = 0;
  bool _opening = false;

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
        widget.book != oldWidget.book ||
        !identical(widget.expected, oldWidget.expected) ||
        widget.bookContext != oldWidget.bookContext) {
      _subscribe();
    }
  }

  void _subscribe() {
    _changes?.cancel();
    final owner = widget.bookContext ?? context;
    final registry = owner.mounted
        ? owner.getInheritedWidgetOfExactType<DownloadScope>()?.downloads.registry
        : null;
    _selection = _load(registry, ++_revision);
    _changes = registry?.changes.listen((_) {
      if (mounted) setState(() => _selection = _load(registry, ++_revision));
    });
  }

  Future<_IllustratedBook?> _load(SourceRegistry? registry, int revision) async {
    final Object? backend = registry?.repository;
    if (registry == null || backend is! IllustratedSource) return null;
    await registry.load();
    if (!mounted || revision != _revision) return null;
    final entry = registry.find(widget.id);
    final book = widget.book;
    if (entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        entry.source.sha256.isEmpty ||
        (widget.expected != null && !identical(entry.source, widget.expected)) ||
        book.url.origin != entry.source.base.origin) {
      return null;
    }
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
    final token = index.token;
    final available = token == null
        ? index.chapters.isNotEmpty
        : token.isNotEmpty && index.origins.isNotEmpty && index.chapters.isEmpty;
    if (!mounted ||
        revision != _revision ||
        !available ||
        !identical(registry.find(entry.source.id), entry)) {
      return null;
    }
    return _IllustratedBook(
      registry: registry,
      backend: backend,
      source: entry.source,
      book: book,
      index: index,
      bookId: widget.bookId,
    );
  }

  @override
  void dispose() {
    _changes?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_IllustratedBook?>(
    future: _selection,
    builder: (context, snapshot) {
      final selection = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done ||
          selection == null ||
          !selection.authorized ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return const SizedBox.shrink();
      }
      final title = context.l10n.imageReaderOnline;
      Future<void> open() async {
        final owner = widget.bookContext ?? context;
        if (_opening || !owner.mounted ||
            !selection.authorized ||
            SecurityScope.maybeOf(context)?.sealed == true) {
          return;
        }
        _opening = true;
        try {
          if (widget.bookContext != null) Navigator.pop(context);
          if (!owner.mounted || !selection.authorized) return;
          await Navigator.of(owner).push<void>(
            MaterialPageRoute(builder: (_) => _IllustratedOnlineReader(selection)),
          );
        } finally {
          _opening = false;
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
            onPressed: open,
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(title),
          ),
        ),
      );
    },
  );
}
