import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../downloads/domain/linked_library.dart';
import '../../downloads/domain/source_library.dart';
import '../../downloads/download_services.dart';
import '../../library/presentation/book_lookup.dart';
import '../../library/presentation/open_library_book.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_attachments.dart';
import '../domain/use_cases.dart';
import 'shared.dart' show SourceIssueLabel;

typedef _Access = ({
  SourceLibrary library,
  SecurityController security,
  ReadingPreferences reading,
  int session,
});

final class _Selection {
  const _Selection(
    this.access,
    this.installation,
    this.backend,
    this.book,
    this.bookId,
    this.revision,
  );

  final _Access access;
  final InstalledSource installation;
  final SourceAttachments backend;
  final Uri book;
  final int? bookId, revision;
  Source get source => installation.source;

  bool get current =>
      !access.security.sealed &&
      access.security.coverSession == access.session &&
      !access.reading.incognito &&
      identical(access.library.registry.find(source.id), installation);

  Future<bool> matchesLink() async {
    if (!current) return false;
    if (bookId == null) return true;
    final link = await access.library.library.linkedCatalog(source.id, book);
    return current &&
        link != null &&
        link.book.id == bookId &&
        link.revision == revision;
  }
}

/// Only visible book details and an open book menu request the offline
/// catalog. An unsupported or empty catalog contributes no action.
class SourceAttachmentAction extends StatefulWidget {
  const SourceAttachmentAction({
    super.key,
    required LinkedBookReference this._link,
    required int this._bookId,
    required BuildContext bookContext,
  }) : _owner = bookContext,
       _match = null;

  const SourceAttachmentAction.forSource({
    super.key,
    required BookMatch this._match,
  }) : _link = null,
       _bookId = null,
       _owner = null;

  final LinkedBookReference? _link;
  final int? _bookId;
  final BuildContext? _owner;
  final BookMatch? _match;
  String get _id => _link?.sourceId ?? _match!.source.id;
  Uri get _book => _link?.book.url ?? _match!.book.url;

  @override
  State<SourceAttachmentAction> createState() => _SourceAttachmentActionState();
}

class _SourceAttachmentActionState extends State<SourceAttachmentAction> {
  _Access? _access;
  StreamSubscription<void>? _changes;
  AttachmentRequest<SourceAttachmentCatalog>? _request;
  _Selection? _selection;
  SourceAttachmentCatalog? _catalog;
  int _generation = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = widget._owner ?? context;
    final library = owner.mounted
        ? owner.getInheritedWidgetOfExactType<DownloadScope>()?.downloads
        : null;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final access =
        library != null &&
            security != null &&
            reading != null &&
            !security.sealed &&
            !reading.incognito
        ? (
            library: library,
            security: security,
            reading: reading,
            session: security.coverSession,
          )
        : null;
    if (_access == access) return;
    _changes?.cancel();
    _access = access;
    _changes = access?.library.registry.changes.listen((_) {
      if (mounted && _selection?.current != true) setState(_schedule);
    });
    _schedule();
  }

  @override
  void didUpdateWidget(SourceAttachmentAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget._id != oldWidget._id ||
        widget._book != oldWidget._book ||
        widget._bookId != oldWidget._bookId ||
        widget._link?.revision != oldWidget._link?.revision ||
        widget._match?.source != oldWidget._match?.source) {
      _schedule();
    }
  }

  void _cancel() {
    _generation++;
    final previous = _request;
    _request = null;
    if (previous != null) {
      unawaited(previous.cancel().catchError((Object _) {}));
    }
  }

  void _schedule() {
    _cancel();
    _selection = null;
    _catalog = null;
    final access = _access;
    final Object? store = access?.library.registry.repository;
    if (access == null || store is! SourceAttachments) return;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && generation == _generation) {
        unawaited(_load(access, store, generation));
      }
    });
  }

  Future<void> _load(
    _Access access,
    SourceAttachments store,
    int generation,
  ) async {
    final registry = access.library.registry;
    bool active() => mounted && generation == _generation;
    try {
      await registry.load();
      if (!active()) return;
      final installed = registry.find(widget._id);
      final book = widget._book;
      if (installed == null ||
          !installed.enabled ||
          installed.source.adult ||
          installed.source.sha256.isEmpty ||
          installed.source.base.origin != book.origin ||
          widget._match != null &&
              !identical(installed.source, widget._match!.source)) {
        return;
      }
      final selection = _Selection(
        access,
        installed,
        store,
        book,
        widget._bookId,
        widget._link?.revision,
      );
      final request = _request = store.attachmentCatalog(
        installed.source,
        book,
        active: () => active() && selection.current,
      );
      final catalog = await request.result;
      if (!active() || !selection.current || catalog.items.isEmpty) return;
      if (!await selection.matchesLink() || !active()) return;
      setState(() {
        _selection = selection;
        _catalog = catalog;
      });
    } catch (_) {
      // Other source capabilities remain available if this optional catalog fails.
    } finally {
      if (active()) _request = null;
    }
  }

  @override
  void dispose() {
    _cancel();
    _changes?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selection = _selection;
    final catalog = _catalog;
    if (selection == null || !selection.current || catalog == null) {
      return const SizedBox.shrink();
    }
    final title = context.l10n.attachmentBrowse;
    void open() {
      final owner = widget._owner ?? context;
      if (!owner.mounted || !selection.current) return;
      if (widget._owner != null) Navigator.pop(context);
      if (!owner.mounted) return;
      unawaited(_showFiles(owner, selection, catalog));
    }

    if (widget._owner != null) {
      return ActionTile(
        icon: Icons.file_download_outlined,
        title: title,
        onTap: open,
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: open,
          icon: const Icon(Icons.file_download_outlined),
          label: Text(title),
        ),
      ),
    );
  }
}

/// The page reader can offer one reviewed chapter without listing the work
/// again or obtaining a second set of transient asset handles.
Future<void> saveIllustratedChapter(
  BuildContext context, {
  required Source source,
  required Uri book,
  required int? bookId,
  required SourceAttachment item,
  required bool Function() current,
}) async {
  final library = context
      .getInheritedWidgetOfExactType<DownloadScope>()
      ?.downloads;
  final security = SecurityScope.maybeOf(context);
  final reading = ReadingScope.maybeOf(context);
  if (library == null ||
      security == null ||
      reading == null ||
      security.sealed ||
      reading.incognito ||
      !current()) {
    return;
  }
  final Object backend = library.registry.repository;
  final entry = library.registry.find(source.id);
  if (backend is! SourceAttachments ||
      entry == null ||
      !entry.enabled ||
      source.adult ||
      !identical(entry.source, source)) {
    notify(context, context.l10n.attachmentExpired);
    return;
  }
  final access = (
    library: library,
    security: security,
    reading: reading,
    session: security.coverSession,
  );
  try {
    final link = bookId == null
        ? null
        : await library.library.linkedCatalog(source.id, book);
    if (!context.mounted || !current()) return;
    final selection = _Selection(
      access,
      entry,
      backend,
      book,
      bookId,
      link?.revision,
    );
    if (!selection.current || (bookId != null && link?.book.id != bookId)) {
      notify(context, context.l10n.attachmentExpired);
      return;
    }
    await _showFiles(context, selection, (items: [item], truncated: false));
  } catch (_) {
    if (context.mounted && current()) {
      notify(context, context.l10n.attachmentImportFailed);
    }
  }
}

// Book actions live in a transient menu. Navigate from its owning page
// after the file sheet closes, resolving the saved ID from the live shelf.
Future<void> _showFiles(
  BuildContext owner,
  _Selection selection,
  SourceAttachmentCatalog catalog,
) async {
  final route = ModalRoute.of(owner);
  final access = selection.access;
  final library = access.library.library;
  bool current() =>
      owner.mounted &&
      route?.isCurrent == true &&
      selection.current &&
      identical(
        owner.getInheritedWidgetOfExactType<DownloadScope>()?.downloads,
        access.library,
      );
  Future<void> open(int id) async {
    if (!current()) return;
    await openBookById(
      owner,
      library: library,
      id: id,
      current: current,
      open: (book, active) => openLibraryBook(
        owner,
        book: book,
        library: library,
        settings: access.reading,
        stillCurrent: active,
      ),
    );
  }

  // A platform dismissal can detach the sheet while storage completes an
  // already approved write. Report it only to the same visible session.
  void settledAfterDismissal(int? id) {
    if (!current()) return;
    final s = owner.l10n;
    if (id == null) {
      notify(owner, s.attachmentImportFailed);
      return;
    }
    ScaffoldMessenger.of(owner)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          persist: false,
          content: Text(s.attachmentLibraryReady),
          action: SnackBarAction(
            label: s.open,
            onPressed: () => unawaited(open(id)),
          ),
        ),
      );
  }

  final id = await sheet<int>(
    owner,
    _AttachmentSheet(selection, catalog, settledAfterDismissal),
  );
  if (id != null && owner.mounted) await open(id);
}

String _kind(AppStrings s, SourceAttachment item) => switch (item.kind) {
  'chapter' => s.attachmentChapter,
  'images' => s.attachmentImageChapter,
  'illustrated' => s.attachmentMixedChapter,
  'document' when item.libraryFormat != null => s.attachmentPublication,
  'document' => s.attachmentDocument,
  'metadata' => s.attachmentMetadata,
  'subtitle' => s.attachmentSubtitle,
  'transcript' => s.attachmentTranscript,
  _ => s.unknown,
};

class _AttachmentSheet extends StatefulWidget {
  const _AttachmentSheet(this.selection, this.catalog, this.onLateResult);
  final _Selection selection;
  final SourceAttachmentCatalog catalog;
  final ValueChanged<int?> onLateResult;

  @override
  State<_AttachmentSheet> createState() => _AttachmentSheetState();
}

class _AttachmentSheetState extends State<_AttachmentSheet> {
  late final _selection = widget.selection;
  late final _access = _selection.access;
  late final StreamSubscription<void> _changes;
  late final Map<String, InstalledSource?> _extractors;
  Future<void> Function()? _cancelSave;
  SourceAttachment? _selected;
  SourceIssue? _issue;
  int? _savedBook;
  bool _savingToLibrary = false;
  bool _committing = false;
  int _generation = 0;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _access.security.addListener(_guard);
    _access.reading.addListener(_guard);
    _changes = _access.library.registry.changes.listen((_) => _guard());
    if (_singleChapter) _selected = widget.catalog.items.single;
    _extractors = {
      for (final item in widget.catalog.items)
        for (final id in item.extractors) id: _access.library.registry.find(id),
    };
  }

  bool get _singleChapter =>
      widget.catalog.items.length == 1 &&
      widget.catalog.items.single.libraryFormat == 'images';

  bool _extractorsActive(SourceAttachment? item) =>
      item == null ||
      item.extractors.every((id) {
        final entry = _extractors[id];
        return entry != null &&
            entry.enabled &&
            !entry.source.adult &&
            identical(_access.library.registry.find(id), entry);
      });

  void _guard() {
    if (!_selection.current || !_extractorsActive(_selected)) _dismiss();
  }

  void _dismiss() {
    if (_closed || !mounted) return;
    _closed = true;
    _cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  void _cancel() {
    _generation++;
    final cancel = _cancelSave;
    _cancelSave = null;
    if (cancel != null && !_committing) {
      unawaited(cancel().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _cancel();
    _access.security.removeListener(_guard);
    _access.reading.removeListener(_guard);
    _changes.cancel();
    super.dispose();
  }

  Future<void> _save(SourceAttachment item, {required bool toLibrary}) async {
    if (_closed ||
        _savedBook != null ||
        _cancelSave != null ||
        _selected != item ||
        !_selection.current ||
        (toLibrary ? item.libraryFormat == null : !item.canExport)) {
      return;
    }
    if (!_extractorsActive(item)) {
      setState(() => _issue = SourceIssue.staleModule);
      return;
    }
    final route = ModalRoute.of(context);
    final generation = ++_generation;
    final lateResult = widget.onLateResult;
    bool present() =>
        mounted &&
        !_closed &&
        generation == _generation &&
        _selection.current &&
        route?.isActive == true &&
        _selected == item &&
        _extractorsActive(item);
    bool active() => present() && route?.isCurrent == true;
    Future<bool> approved() async {
      if (!active() || !await _selection.matchesLink()) return false;
      return active() &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    }

    Future<T> start<T>(AttachmentRequest<T> request) {
      setState(() {
        _issue = null;
        _cancelSave = request.cancel;
      });
      return request.result;
    }

    if (!active()) return;
    _savingToLibrary = toLibrary;
    try {
      if (toLibrary) {
        final id = await start(
          _selection.backend.importAttachment(
            _selection.source,
            _selection.book,
            item,
            approved: approved,
            onCommitting: () {
              if (!active() ||
                  WidgetsBinding.instance.lifecycleState !=
                      AppLifecycleState.resumed) {
                throw const SourceFailure(SourceIssue.cancelled);
              }
              setState(() => _committing = true);
            },
          ),
        );
        if (id < 1 || id > 0xffffffff || id == _selection.bookId) {
          throw const SourceFailure(SourceIssue.catalogLibrary);
        }
        if (!_selection.current || !_extractorsActive(item)) return;
        _access.library.forget(id);
        if (!present()) {
          if (_committing) lateResult(id);
          return;
        }
        setState(() => _savedBook = id);
      } else {
        final saved = await start(
          _selection.backend.exportAttachment(
            _selection.source,
            _selection.book,
            item,
            approved: approved,
          ),
        );
        if (!mounted || !active() || !saved) return;
        notify(context, context.l10n.attachmentSaved);
        Navigator.pop(context);
      }
    } catch (error) {
      if (present()) {
        setState(() => _issue = SourceFailure.reason(error));
      } else if (_committing && _selection.current && _extractorsActive(item)) {
        lateResult(null);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _cancelSave = null;
          _committing = false;
        });
      }
    }
  }

  String _failure(AppStrings s, SourceIssue issue) => switch (issue) {
    SourceIssue.staleModule ||
    SourceIssue.expired ||
    SourceIssue.changed ||
    SourceIssue.cancelled ||
    SourceIssue.noLink => s.attachmentExpired,
    SourceIssue.unavailable || SourceIssue.catalogLibrary
        when _savingToLibrary =>
      s.attachmentImportFailed,
    SourceIssue.unavailable => s.attachmentFailed,
    SourceIssue.fileLimit when _savingToLibrary => s.attachmentImportLimit,
    SourceIssue.fileLimit => s.attachmentLimit,
    _ => issue.label(s),
  };

  @override
  Widget build(BuildContext context) {
    if (_closed ||
        !_selection.current ||
        !identical(SecurityScope.maybeOf(context), _access.security) ||
        !identical(ReadingScope.maybeOf(context), _access.reading)) {
      _dismiss();
      return const SizedBox.shrink();
    }
    final item = _selected;
    if (item == null) return _list(context);
    if (_savedBook case final id?) return _ready(context, item, id);
    return PopScope<int>(canPop: !_committing, child: _review(context, item));
  }

  Widget _ready(BuildContext context, SourceAttachment item, int id) {
    final s = context.l10n;
    final theme = Theme.of(context);
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            s.attachmentLibraryReady,
            style: theme.textTheme.titleLarge,
          ),
        ),
        const SizedBox(height: Space.sm),
        Text(item.title, style: theme.textTheme.titleMedium),
        const SizedBox(height: Space.lg),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s.done),
            ),
            FilledButton.icon(
              onPressed: () {
                if (!_closed &&
                    _selection.current &&
                    ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.pop(context, id);
                }
              },
              icon: const Icon(Icons.menu_book_rounded),
              label: Text(s.open),
            ),
          ],
        ),
      ],
    );
  }

  Widget _list(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final catalog = widget.catalog;
    return ListView.builder(
      key: const PageStorageKey('source-attachments'),
      padding: Space.sheet,
      shrinkWrap: true,
      itemCount: catalog.items.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s.attachmentBrowse, style: theme.textTheme.titleLarge),
              const SizedBox(height: Space.sm),
              Text(s.attachmentIntro),
              if (catalog.truncated) Text(s.attachmentTruncated),
              const SizedBox(height: Space.md),
            ],
          );
        }
        final item = catalog.items[index - 1];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(switch (item.kind) {
            'subtitle' || 'transcript' => Icons.subtitles_outlined,
            'metadata' => Icons.info_outline_rounded,
            _ => Icons.description_outlined,
          }),
          title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            [
              _kind(s, item),
              if (item.libraryFormat case final format?) format.toUpperCase(),
              if (item.canExport && item.extension != item.libraryFormat)
                item.extension.toUpperCase(),
              ?item.language,
            ].join(' · '),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => setState(() {
            _selected = item;
            _issue = null;
          }),
        );
      },
    );
  }

  Widget _review(BuildContext context, SourceAttachment item) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final busy = _cancelSave != null;
    final canImport = item.libraryFormat != null;
    final label = theme.textTheme.titleSmall;
    void exportFile() => unawaited(_save(item, toLibrary: false));
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(
          canImport ? s.attachmentReviewFile : s.attachmentReview,
          style: theme.textTheme.titleLarge,
        ),
        const SizedBox(height: Space.md),
        Text(item.title, style: theme.textTheme.titleMedium),
        Text(
          [_selection.source.name, _kind(s, item), ?item.language].join(' · '),
        ),
        Text(
          item.size == 0
              ? s.attachmentUnknownSize
              : s.attachmentSize(item.size),
        ),
        if (item.libraryFormat case final format?) ...[
          const SizedBox(height: Space.md),
          Text(
            format == 'images'
                ? s.attachmentSaveToLibrary
                : s.attachmentLibraryFormat(format.toUpperCase()),
            style: label,
          ),
          Text(s.attachmentIndependent),
          Text(switch (format) {
            'images' => s.attachmentPageHint,
            'pdf' => s.attachmentPdfHint,
            'epub' || 'cbz' => s.attachmentIllustratedHint,
            _ => s.attachmentTextHint,
          }),
        ],
        if (item.canExport) ...[
          const SizedBox(height: Space.md),
          Text(s.attachmentFilename, style: label),
          Text(item.filename, textDirection: TextDirection.ltr),
          if (item.kind == 'document') Text(s.attachmentDocumentHint),
          if (item.kind == 'metadata') Text(s.attachmentMetadataHint),
          Text(s.attachmentExportLimit),
        ],
        if (item.extractors.isNotEmpty) ...[
          const SizedBox(height: Space.md),
          Text(s.attachmentExtractors, style: label),
          for (final id in item.extractors)
            Text(id, textDirection: TextDirection.ltr),
        ],
        const Divider(),
        Text(
          item.origins.isEmpty ? s.attachmentLocal : s.attachmentOrigins,
          style: label,
        ),
        for (final origin in item.origins)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xs),
            child: Text(origin, textDirection: TextDirection.ltr),
          ),
        if (_issue case final issue?) ...[
          const SizedBox(height: Space.md),
          Semantics(
            liveRegion: true,
            child: Text(
              _failure(s, issue),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        ],
        const SizedBox(height: Space.lg),
        if (busy) ...[
          if (_committing)
            Semantics(liveRegion: true, child: Text(s.attachmentSaving)),
          const LinearProgressIndicator(),
          const SizedBox(height: Space.md),
        ],
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            TextButton(
              onPressed: _committing
                  ? null
                  : () {
                      if (_committing) return;
                      if (_singleChapter && _cancelSave == null) {
                        Navigator.pop(context);
                        return;
                      }
                      setState(() {
                        if (_cancelSave != null) {
                          _cancel();
                        } else {
                          _selected = null;
                        }
                        _issue = null;
                      });
                    },
              child: Text(s.cancel),
            ),
            if (item.canExport && canImport)
              OutlinedButton.icon(
                onPressed: busy ? null : exportFile,
                icon: const Icon(Icons.file_download_outlined),
                label: Text(s.exportAction),
              )
            else if (item.canExport)
              FilledButton.icon(
                onPressed: busy ? null : exportFile,
                icon: const Icon(Icons.file_download_outlined),
                label: Text(s.exportAction),
              ),
            if (canImport)
              FilledButton.icon(
                onPressed: busy ? null : () => _save(item, toLibrary: true),
                icon: const Icon(Icons.library_add_rounded),
                label: Text(s.attachmentSaveToLibrary),
              ),
          ],
        ),
      ],
    );
  }
}
