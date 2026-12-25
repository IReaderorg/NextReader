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
  const _Selection(this.access, this.installation, this.backend, this.book,
      this.bookId, this.revision);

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
    return current && link != null && link.book.id == bookId && link.revision == revision;
  }
}

/// Only visible book details and an open book menu request the offline
/// catalog. An unsupported or empty catalog contributes no action.
class SourceAttachmentAction extends StatefulWidget {
  const SourceAttachmentAction({
    super.key,
    required LinkedBook link,
    required int bookId,
    required BuildContext bookContext,
  }) : _link = link,
       _bookId = bookId,
       _owner = bookContext,
       _match = null;

  const SourceAttachmentAction.forSource({super.key, required BookMatch match})
    : _match = match,
      _link = null,
      _bookId = null,
      _owner = null;

  final LinkedBook? _link;
  final int? _bookId;
  final BuildContext? _owner;
  final BookMatch? _match;
  String get _id => _link?.sourceId ?? _match!.source.id;
  Uri get _book => _link?.details.book.url ?? _match!.book.url;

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
    final access = library != null && security != null && reading != null &&
            !security.sealed && !reading.incognito
        ? (library: library, security: security, reading: reading, session: security.coverSession)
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
    if (previous != null) unawaited(previous.cancel().catchError((Object _) {}));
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

  Future<void> _load(_Access access, SourceAttachments store, int generation) async {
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
          widget._match != null && !identical(installed.source, widget._match!.source)) {
        return;
      }
      final selection = _Selection(
        access, installed, store, book, widget._bookId, widget._link?.revision,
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
      unawaited(sheet<void>(owner, _AttachmentSheet(selection, catalog)));
    }
    if (widget._owner != null) {
      return ActionTile(icon: Icons.file_download_outlined, title: title, onTap: open);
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

String _kind(AppStrings s, SourceAttachment item) => switch (item.kind) {
  'chapter' => s.attachmentChapter,
  'document' => s.attachmentDocument,
  'metadata' => s.attachmentMetadata,
  'subtitle' => s.attachmentSubtitle,
  'transcript' => s.attachmentTranscript,
  _ => s.unknown,
};

class _AttachmentSheet extends StatefulWidget {
  const _AttachmentSheet(this.selection, this.catalog);
  final _Selection selection;
  final SourceAttachmentCatalog catalog;

  @override
  State<_AttachmentSheet> createState() => _AttachmentSheetState();
}

class _AttachmentSheetState extends State<_AttachmentSheet> {
  late final _selection = widget.selection;
  late final _access = _selection.access;
  late final StreamSubscription<void> _changes;
  late final Map<String, InstalledSource?> _extractors;
  AttachmentRequest<bool>? _request;
  SourceAttachment? _selected;
  SourceIssue? _issue;
  int _generation = 0;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _access.security.addListener(_guard);
    _access.reading.addListener(_guard);
    _changes = _access.library.registry.changes.listen((_) => _guard());
    _extractors = {
      for (final item in widget.catalog.items)
        if (item.extractor case final id?) id: _access.library.registry.find(id),
    };
  }

  bool _extractorActive(String? id) {
    if (id == null) return true;
    final entry = _extractors[id];
    return entry != null && entry.enabled && !entry.source.adult &&
        identical(_access.library.registry.find(id), entry);
  }

  void _guard() {
    if (!_selection.current || !_extractorActive(_selected?.extractor)) _dismiss();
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
    final pending = _request;
    _request = null;
    if (pending != null) unawaited(pending.cancel().catchError((Object _) {}));
  }

  @override
  void dispose() {
    _cancel();
    _access.security.removeListener(_guard);
    _access.reading.removeListener(_guard);
    _changes.cancel();
    super.dispose();
  }

  Future<void> _export(SourceAttachment item) async {
    if (_request != null || _selected != item || !_selection.current) return;
    if (!_extractorActive(item.extractor)) {
      setState(() => _issue = SourceIssue.staleModule);
      return;
    }
    final route = ModalRoute.of(context);
    final generation = ++_generation;
    bool active() =>
        mounted && !_closed && generation == _generation && _selection.current &&
        route?.isCurrent == true && _selected == item && _extractorActive(item.extractor);
    Future<bool> approved() async {
      if (!active() || !await _selection.matchesLink()) return false;
      return active() && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    }
    if (!active()) return;
    try {
      final request = _selection.backend.exportAttachment(
        _selection.source,
        _selection.book,
        item,
        approved: approved,
      );
      setState(() {
        _issue = null;
        _request = request;
      });
      final saved = await request.result;
      if (!mounted || !active() || !saved) return;
      notify(context, context.l10n.attachmentSaved);
      Navigator.pop(context);
    } catch (error) {
      if (active()) setState(() => _issue = SourceFailure.reason(error));
    } finally {
      if (mounted && generation == _generation) setState(() => _request = null);
    }
  }

  String _failure(AppStrings s, SourceIssue issue) => switch (issue) {
    SourceIssue.staleModule || SourceIssue.expired || SourceIssue.changed ||
    SourceIssue.cancelled || SourceIssue.noLink => s.attachmentExpired,
    SourceIssue.unavailable => s.attachmentFailed,
    SourceIssue.fileLimit => s.attachmentLimit,
    _ => issue.label(s),
  };

  @override
  Widget build(BuildContext context) {
    if (_closed || !_selection.current ||
        !identical(SecurityScope.maybeOf(context), _access.security) ||
        !identical(ReadingScope.maybeOf(context), _access.reading)) {
      _dismiss();
      return const SizedBox.shrink();
    }
    final item = _selected;
    return item == null ? _list(context) : _review(context, item);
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
          subtitle: Text([
            _kind(s, item),
            item.extension.toUpperCase(),
            if (item.language case final language?) language,
          ].join(' · ')),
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
    final busy = _request != null;
    final label = theme.textTheme.titleSmall;
    return ListView(
      padding: Space.sheet,
      shrinkWrap: true,
      children: [
        Text(s.attachmentReview, style: theme.textTheme.titleLarge),
        const SizedBox(height: Space.md),
        Text(item.title, style: theme.textTheme.titleMedium),
        Text([
          _selection.source.name,
          _kind(s, item),
          if (item.language case final language?) language,
        ].join(' · ')),
        Text(item.size == 0 ? s.attachmentUnknownSize : s.attachmentSize(item.size)),
        const SizedBox(height: Space.md),
        Text(s.attachmentFilename, style: label),
        Text(item.filename, textDirection: TextDirection.ltr),
        if (item.kind == 'document') Text(s.attachmentDocumentHint),
        if (item.kind == 'metadata') Text(s.attachmentMetadataHint),
        if (item.extractor case final extractor?) ...[
          const SizedBox(height: Space.md),
          Text(s.attachmentExtractor, style: label),
          Text(extractor, textDirection: TextDirection.ltr),
        ],
        const Divider(),
        Text(item.origins.isEmpty ? s.attachmentLocal : s.attachmentOrigins, style: label),
        for (final origin in item.origins)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xs),
            child: Text(origin, textDirection: TextDirection.ltr),
          ),
        if (_issue case final issue?) ...[
          const SizedBox(height: Space.md),
          Text(_failure(s, issue), style: TextStyle(color: theme.colorScheme.error)),
        ],
        const SizedBox(height: Space.lg),
        if (busy) const LinearProgressIndicator(),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: Space.sm,
          runSpacing: Space.sm,
          children: [
            TextButton(
              onPressed: () => setState(() {
                if (busy) {
                  _cancel();
                } else {
                  _selected = null;
                }
                _issue = null;
              }),
              child: Text(s.cancel),
            ),
            FilledButton.icon(
              onPressed: busy ? null : () => _export(item),
              icon: const Icon(Icons.file_download_outlined),
              label: Text(s.exportAction),
            ),
          ],
        ),
      ],
    );
  }
}
