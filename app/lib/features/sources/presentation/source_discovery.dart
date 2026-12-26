import 'dart:async';

import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart' show ActionTile, SettingsGroup, sheet;
import '../../../design/navigation.dart' show SectionHeader;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences, ShelfLayout;
import '../../downloads/download_services.dart';
import '../../library/presentation/book_tile.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/source_discovery.dart';
import 'catalog_cover.dart';
import 'details_page.dart';
import 'shared.dart';
import 'source_recovery.dart';

part 'discovery_filters.dart';
part 'discovery_results.dart';

/// Only read the installed module's local capabilities here. Actual discovery
/// runs on the explicit section, action or search selected by the reader.
class SourceDiscoveryEntry extends StatefulWidget {
  const SourceDiscoveryEntry({
    super.key,
    required this.source,
    required this.onSave,
    this.book,
    this.open,
  });

  final Source source;
  final SaveSelection onSave;
  final RemoteBook? book;
  final Future<void> Function(WidgetBuilder builder)? open;

  @override
  State<SourceDiscoveryEntry> createState() => _SourceDiscoveryEntryState();
}

class _DiscoveryHost {
  const _DiscoveryHost(this.registry, this.source, this.backend, this.schema);

  final SourceRegistry registry;
  final Source source;
  final SourceDiscovery backend;
  final DiscoverySchema schema;

  bool get allowed {
    final entry = registry.find(source.id);
    return entry != null && entry.enabled && identical(entry.source, source);
  }

  bool get filtered =>
      schema.facets.isNotEmpty ||
      schema.sorts.isNotEmpty ||
      schema.variants.isNotEmpty ||
      schema.editions.isNotEmpty;

  DiscoveryOption? target(DiscoveryAction action) => schema.sections
      .where(
        (section) =>
            section.key == action.section &&
            !section.needsQuery &&
            section.availableFor(book: action.bookUrl != null),
      )
      .singleOrNull;
}

class _SourceDiscoveryEntryState extends State<SourceDiscoveryEntry> {
  late Future<_DiscoveryHost?> _metadata;

  @override
  void initState() {
    super.initState();
    _metadata = _load();
  }

  @override
  void didUpdateWidget(SourceDiscoveryEntry oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.source, oldWidget.source)) _metadata = _load();
  }

  Future<_DiscoveryHost?> _load() async {
    final registry = DownloadScope.of(context).registry;
    final Object backend = registry.repository;
    final source = widget.source;
    if (source.extractorOnly ||
        backend is! SourceDiscovery ||
        source.sha256.isEmpty) {
      return null;
    }
    await registry.load();
    if (!mounted || !identical(widget.source, source)) return null;
    final entry = registry.find(source.id);
    if (entry == null || !entry.enabled || !identical(entry.source, source)) {
      return null;
    }
    final schema = await backend.discoverySchema(source);
    if (schema.sections.isEmpty) return null;
    return _DiscoveryHost(registry, source, backend, schema);
  }

  Future<void> _choose(
    _DiscoveryHost host,
    List<DiscoveryOption> sections,
  ) async {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final book = widget.book;
    bool current() =>
        mounted &&
        host.allowed &&
        identical(host.source, widget.source) &&
        widget.book == book &&
        security?.sealed != true &&
        security?.coverSession == session &&
        ModalRoute.of(context)?.isCurrent == true;
    if (!current()) return;
    final section = await sheet<DiscoveryOption>(
      context,
      sourceAccess(
        host.registry,
        host.source.adult,
        (context) => ListView.builder(
          padding: Space.sheet,
          shrinkWrap: true,
          itemCount: sections.length + 1,
          itemBuilder: (context, index) {
            final s = context.l10n;
            if (index == 0) {
              return ListTile(
                leading: const Icon(Icons.explore_outlined),
                title: Text(book?.title ?? host.source.name),
                subtitle: Text(
                  [s.sourceDiscoverSections, s.sourceDiscoverHint].join('\n'),
                ),
              );
            }
            final row = sections[index - 1];
            return ActionTile(
              icon: _icon(row.kind),
              title: row.label,
              subtitle: switch (row.kind) {
                'suggest' => s.sourceDiscoverSuggest,
                'externalId' => s.sourceDiscoverIdHint,
                'directLink' => s.sourceDiscoverLinkHint,
                _ => null,
              },
              onTap: () => Navigator.pop(context, row),
            );
          },
        ),
      ),
    );
    if (section == null || !mounted || !current()) return;
    final onSave = widget.onSave;
    Widget results(BuildContext context) => sourceAccess(
      host.registry,
      host.source.adult,
      (_) => _DiscoveryResults(
        host: host,
        section: section,
        bookUrl: book?.url,
        onSave: onSave,
      ),
    );
    final open = widget.open;
    if (open != null) {
      await open(results);
    } else {
      await Navigator.of(context)
          .push<void>(MaterialPageRoute(builder: results));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<_DiscoveryHost?>(
    future: _metadata,
    builder: (context, snapshot) {
      final host = snapshot.data;
      if (snapshot.connectionState != ConnectionState.done ||
          host == null ||
          !host.allowed ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return const SizedBox.shrink();
      }
      final book = widget.book != null;
      final sections = host.schema.sections
          .where((item) => item.availableFor(book: book))
          .toList(growable: false);
      if (sections.isEmpty) return const SizedBox.shrink();
      final s = context.l10n;
      if (!book) {
        return IconButton(
          tooltip: s.sourceDiscover,
          icon: const Icon(Icons.explore_outlined),
          onPressed: () => _choose(host, sections),
        );
      }
      return ActionTile(
        icon: Icons.explore_outlined,
        title: sections.every((item) => item.kind == 'related')
            ? s.sourceDiscoverRelated
            : s.sourceDiscoverActions,
        subtitle: sections.take(3).map((item) => item.label).join(' · '),
        onTap: () => _choose(host, sections),
      );
    },
  );
}

IconData _icon(String kind) => switch (kind) {
  'home' => Icons.home_outlined,
  'popular' || 'trending' => Icons.trending_up_rounded,
  'ranking' => Icons.leaderboard_outlined,
  'latest' => Icons.new_releases_outlined,
  'calendar' || 'schedule' => Icons.calendar_month_outlined,
  'tags' || 'genres' => Icons.sell_outlined,
  'author' || 'creator' => Icons.person_outline_rounded,
  'cast' || 'groups' => Icons.groups_outlined,
  'studio' => Icons.apartment_rounded,
  'servers' => Icons.dns_outlined,
  'directLink' => Icons.link_rounded,
  'externalId' => Icons.tag_rounded,
  'search' || 'suggest' => Icons.search_rounded,
  'order' => Icons.format_list_numbered_rounded,
  'editions' => Icons.collections_bookmark_outlined,
  'recommendations' => Icons.auto_awesome_outlined,
  _ => Icons.library_books_outlined,
};
