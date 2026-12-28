import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/source_library.dart';
import '../../library/domain/library.dart';
import '../../migration/domain/migration.dart';
import '../../migration/presentation/migration_dialog.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import 'source_badge.dart';

/// Both lists are local. Only the reviewed migration dialog searches a target.
Future<void> showLinkedBookMigration(
  BuildContext context,
  SourceLibrary service, {
  VoidCallback? onChanged,
}) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final route = ModalRoute.of(context);
  bool active() =>
      context.mounted &&
      route?.isCurrent == true &&
      security?.sealed != true &&
      security?.coverSession == session;
  if (!active()) return;
  try {
    await service.registry.load();
    if (!active()) return;
    final library = service.library;
    final grouped = library is MigrationCandidateRepository;
    // Older repositories only support the original linked-ID picker.
    final fallback = grouped ? null : await library.linkedIds();
    if (!context.mounted || !active()) return;
    if (fallback != null && fallback.isEmpty) {
      notify(context, context.l10n.migrationNone);
      return;
    }
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => _MigrationPicker(
          service: service,
          session: session,
          fallback: fallback,
          onChanged: onChanged,
        ),
      ),
    );
  } catch (_) {
    if (context.mounted && active()) {
      notify(context, context.l10n.safeMigrationLoad);
    }
  }
}

class _MigrationPicker extends StatefulWidget {
  const _MigrationPicker({
    required this.service,
    required this.session,
    this.source,
    this.fallback,
    this.onChanged,
  });

  final SourceLibrary service;
  final int? session;
  final InstalledSource? source;
  final List<int>? fallback;
  final VoidCallback? onChanged;

  @override
  State<_MigrationPicker> createState() => _MigrationPickerState();
}

class _MigrationPickerState extends State<_MigrationPicker> {
  final _query = TextEditingController();
  final _previous = <int>[];
  Timer? _timer;
  SecurityController? _security;
  List<MigrationGroup> _groups = const [];
  List<Book> _books = const [];
  int _generation = 0, _after = 0;
  int? _next;
  bool _loading = true, _failed = false, _long = false, _opening = false;
  bool get _sourceList => widget.source == null && widget.fallback == null;
  SourceRegistry get _registry => widget.service.registry;

  bool get _visible {
    final source = widget.source;
    return mounted &&
        _security?.sealed != true &&
        _security?.coverSession == widget.session &&
        (source == null || identical(_registry.find(source.source.id), source));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _security = SecurityScope.maybeOf(context);
    if (_generation == 0 && _visible) _load();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _search(String value) {
    _timer?.cancel();
    _generation++;
    _after = 0;
    _previous.clear();
    setState(() {
      _long = utf8.encode(value.trim()).length > 512;
      _loading = !_long;
      _failed = false;
      _books = const [];
      _next = null;
    });
    if (!_long) _timer = Timer(const Duration(milliseconds: 250), _load);
  }

  Future<void> _load() async {
    if (!_visible) return;
    final request = ++_generation;
    bool current() => _visible && request == _generation;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final library = widget.service.library;
      final fallback = widget.fallback;
      final List<int> ids;
      final int? next;
      if (fallback != null) {
        ids = fallback.skip(_after).take(64).toList();
        final end = _after + ids.length;
        next = end < fallback.length ? end : null;
      } else {
        final page = await (library as MigrationCandidateRepository)
            .migrationCandidates(
              sourceId: widget.source?.source.id,
              after: _after,
              query: _query.text.trim(),
            );
        if (!current()) return;
        if (_sourceList) {
          _groups = page.groups;
          return;
        }
        ids = page.ids;
        if (ids.length > 64 ||
            page.more && (ids.isEmpty || ids.last <= _after)) {
          throw StateError('Invalid migration page');
        }
        next = page.more ? ids.last : null;
      }
      final rows = ids.isEmpty ? const <Book>[] : await library.shelfPage(ids);
      if (!current()) return;
      final expected = widget.source?.source.id;
      if (rows.length != ids.length ||
          rows.indexed.any(
            (row) =>
                row.$2.id != ids[row.$1] ||
                expected != null && row.$2.sourceId != expected,
          )) {
        throw StateError('Migration candidates changed');
      }
      _books = rows;
      _next = next;
    } catch (_) {
      if (current()) _failed = true;
    } finally {
      if (current()) setState(() => _loading = false);
    }
  }

  Future<void> _chooseSource(InstalledSource source) async {
    if (!_visible ||
        _opening ||
        !identical(_registry.find(source.source.id), source)) {
      return;
    }
    setState(() => _opening = true);
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _MigrationPicker(
            service: widget.service,
            session: widget.session,
            source: source,
            onChanged: widget.onChanged,
          ),
        ),
      );
      if (_visible) await _load();
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _open(Book book, InstalledSource source) async {
    final request = _generation;
    final route = ModalRoute.of(context);
    final service = widget.service;
    final changedLibrary = widget.onChanged;
    final installations = _registry.entries;
    bool active() =>
        _visible &&
        request == _generation &&
        route?.isActive == true &&
        identical(_registry.entries, installations) &&
        identical(_registry.find(source.source.id), source);
    if (_opening || !active() || route?.isCurrent != true) return;
    FocusScope.of(context).unfocus();
    setState(() => _opening = true);
    try {
      final origin = await service.migrationOrigin(book.id);
      if (!active()) return;
      final link = await service.library.linkedBook(book.id);
      if (!mounted || !active() || route?.isCurrent != true) return;
      if (origin == null ||
          link == null ||
          link.sourceId != book.sourceId ||
          origin.sourceId != null && origin.sourceId != link.sourceId ||
          origin.bookUrl != null &&
              Uri.tryParse(origin.bookUrl!) != link.details.book.url) {
        notify(context, context.l10n.sourceRecoveryUnavailable);
        await _load();
        return;
      }
      final changed = await showMigration(
        context,
        book: book,
        service: service,
        origin: origin,
        revision: link.revision,
        active: active,
      );
      if (!changed) return;
      service.forget(book.id);
      changedLibrary?.call();
      if (!mounted || !active()) return;
      notify(context, context.l10n.bookLinksUpdated);
      await _load();
      if (_visible && !_failed && _books.isEmpty && _previous.isNotEmpty) {
        _after = _previous.removeLast();
        await _load();
      }
    } catch (_) {
      if (mounted && active()) notify(context, context.l10n.safeMigrationLoad);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Widget _list(AppStrings s) {
    if (_loading) return const Center(child: LoadingSpinner.page());
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(s.safeMigrationLoad),
            TextButton(onPressed: _load, child: Text(s.retry)),
          ],
        ),
      );
    }
    if (_long) return const SizedBox.shrink();
    final visible = {
      for (final item in _registry.entries)
        if (!item.source.extractorOnly) item.source.id: item,
    };
    if (_sourceList) {
      final groups = _groups
          .where((row) => visible.containsKey(row.sourceId))
          .toList();
      if (groups.isEmpty) return Center(child: Text(s.migrationNone));
      return ListView.builder(
        padding: const EdgeInsets.all(Space.md),
        itemCount: groups.length,
        itemBuilder: (context, index) {
          final group = groups[index];
          final entry = visible[group.sourceId]!;
          return ListTile(
            key: ValueKey(group.sourceId),
            leading: SourceBadge(entry.source.name),
            title: Text(entry.source.name),
            subtitle: Text(entry.source.id),
            trailing: Semantics(
              label: s.migrationPickerCount(group.count),
              excludeSemantics: true,
              child: CountBadge(group.count),
            ),
            onTap: _opening ? null : () => _chooseSource(entry),
          );
        },
      );
    }
    final rows = _books
        .where((book) => visible.containsKey(book.sourceId))
        .toList();
    return ListView.builder(
      key: ValueKey((_after, _query.text)),
      padding: const EdgeInsets.all(Space.md),
      itemCount: rows.length + 1,
      itemBuilder: (context, index) {
        if (index == rows.length) {
          return Column(
            children: [
              if (rows.isEmpty) Text(s.migrationNone),
              Wrap(
                children: [
                  if (_previous.isNotEmpty)
                    TextButton(
                      onPressed: _opening
                          ? null
                          : () {
                              _after = _previous.removeLast();
                              _load();
                            },
                      child: Text(s.migrationPickerPrevious),
                    ),
                  if (_next case final next?)
                    TextButton(
                      onPressed: _opening
                          ? null
                          : () {
                              _previous.add(_after);
                              _after = next;
                              _load();
                            },
                      child: Text(s.nextPage),
                    ),
                ],
              ),
            ],
          );
        }
        final book = rows[index];
        final entry = visible[book.sourceId]!;
        return ListTile(
          key: ValueKey(book.id),
          title: Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            widget.source == null ? entry.source.name : book.author,
          ),
          trailing: const Icon(Icons.swap_horiz_rounded),
          onTap: _opening ? null : () => _open(book, entry),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return StreamBuilder<void>(
      stream: _registry.changes,
      builder: (context, _) {
        final valid = _visible;
        final source = valid ? widget.source : null;
        return Scaffold(
          appBar: AppBar(
            title: Text(source?.source.name ?? s.sourceMigrateFrom),
          ),
          body: SafeArea(
            child: !valid
                ? Center(child: Text(s.sourceRecoveryUnavailable))
                : Column(
                    children: [
                      if (source != null)
                        Padding(
                          padding: const EdgeInsets.all(Space.md),
                          child: TextField(
                            controller: _query,
                            enabled: !_opening,
                            maxLength: 512,
                            autocorrect: false,
                            enableSuggestions: false,
                            onChanged: _search,
                            decoration: InputDecoration(
                              labelText: s.migrationPickerSearch,
                              prefixIcon: const Icon(Icons.search_rounded),
                              counterText: '',
                              errorText: _long ? s.migrationPickerLimit : null,
                              suffixIcon: _query.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: s.clear,
                                      icon: const Icon(Icons.clear_rounded),
                                      onPressed: () {
                                        _query.clear();
                                        _search('');
                                      },
                                    ),
                            ),
                          ),
                        ),
                      if (_opening) const LoadingBar(),
                      Expanded(child: _list(s)),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
