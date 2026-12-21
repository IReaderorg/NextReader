import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../downloads/domain/source_library.dart';
import '../../library/domain/library.dart';
import '../../migration/presentation/migration_dialog.dart';
import '../../security/security_controller.dart';

/// Read only local, currently visible links. The existing migration dialog
/// owns the source search, matching, review and final confirmation.
Future<void> showLinkedBookMigration(
  BuildContext context,
  SourceLibrary service,
) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final route = ModalRoute.of(context);
  bool active() => context.mounted && route?.isCurrent == true &&
      security?.sealed != true && security?.coverSession == session;
  if (!active()) return;
  try {
    await service.registry.load();
    if (!active()) return;
    final ids = await service.library.linkedIds();
    if (!context.mounted || !active()) return;
    if (ids.isEmpty) {
      notify(context, context.l10n.migrationNone);
      return;
    }
    final book = await Navigator.of(context).push<Book>(MaterialPageRoute(
      builder: (_) => _LinkedBooks(service: service, ids: ids, session: session),
    ));
    if (book == null || !active()) return;
    final origin = await service.migrationOrigin(book.id);
    final link = await service.library.linkedBook(book.id);
    if (!context.mounted || !active()) return;
    if (origin == null || link == null || link.sourceId != book.sourceId ||
        service.registry.find(link.sourceId) == null) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    final changed = await showMigration(
      context,
      book: book,
      service: service,
      origin: origin,
      revision: link.revision,
    );
    if (changed && context.mounted && active()) {
      service.forget(book.id);
      notify(context, context.l10n.bookLinksUpdated);
    }
  } catch (_) {
    if (context.mounted && active()) notify(context, context.l10n.safeMigrationLoad);
  }
}

class _LinkedBooks extends StatefulWidget {
  const _LinkedBooks({required this.service, required this.ids, required this.session});
  final SourceLibrary service;
  final List<int> ids;
  final int? session;

  @override
  State<_LinkedBooks> createState() => _LinkedBooksState();
}

class _LinkedBooksState extends State<_LinkedBooks> {
  final _books = <Book>[];
  int _offset = 0;
  bool _loading = false, _failed = false;

  @override
  void initState() {
    super.initState();
    _more();
  }

  Future<void> _more() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final ids = widget.ids.skip(_offset).take(64).toList();
      final page = await widget.service.library.shelfPage(ids);
      if (!mounted) return;
      _books.addAll(page);
      _offset += ids.length;
    } catch (_) {
      _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final registry = widget.service.registry;
    final security = SecurityScope.maybeOf(context);
    return Scaffold(
      appBar: AppBar(title: Text(s.sourceMigrateFrom)),
      body: SafeArea(
        child: StreamBuilder<void>(
          stream: registry.changes,
          builder: (_, _) {
            if (security?.sealed == true || security?.coverSession != widget.session) {
              return const SizedBox.shrink();
            }
            final visible = {for (final item in registry.entries) item.source.id: item.source};
            final rows = _books.where((book) => visible.containsKey(book.sourceId)).toList();
            return ListView.builder(
              padding: const EdgeInsets.all(Space.md),
              itemCount: rows.length + 1,
              itemBuilder: (_, i) {
                if (i == rows.length) {
                  if (_loading) return const Center(child: CircularProgressIndicator());
                  if (_offset < widget.ids.length) {
                    return TextButton(
                      onPressed: _more,
                      child: Text(_failed ? s.retry : s.activityMore),
                    );
                  }
                  return rows.isEmpty ? Center(child: Text(s.migrationNone)) : const SizedBox.shrink();
                }
                final book = rows[i];
                final source = visible[book.sourceId]!;
                return ListTile(
                  title: Text(book.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(source.name),
                  trailing: const Icon(Icons.swap_horiz_rounded),
                  onTap: () {
                    if (security?.sealed != true && security?.coverSession == widget.session &&
                        identical(registry.find(source.id)?.source, source)) {
                      Navigator.pop(context, book);
                    }
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }
}
