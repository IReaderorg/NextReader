import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/source_diagnostics.dart';

/// Loading this panel reads the engine's observations. It never requests a
/// page from the source or starts a periodic probe.
class SourceHealthSection extends StatefulWidget {
  const SourceHealthSection({
    super.key,
    required this.reader,
    required this.entry,
    required this.registry,
  });

  final SourceHealthReader reader;
  final InstalledSource entry;
  final SourceRegistry registry;

  @override
  State<SourceHealthSection> createState() => _SourceHealthSectionState();
}

class _SourceHealthSectionState extends State<SourceHealthSection> {
  List<SourceHealth>? _rows;
  bool _loading = false, _failed = false;

  bool get _current =>
      mounted &&
      identical(widget.entry, widget.registry.find(widget.entry.source.id)) &&
      SecurityScope.maybeOf(context)?.sealed != true;

  Future<void> _load() async {
    if (_loading || !_current) return;
    setState(() {
      _loading = true;
      _failed = false;
      _rows = null;
    });
    try {
      final rows = await widget.reader.sourceHealth(widget.entry.source);
      if (_current) _rows = rows;
    } catch (_) {
      if (_current) _failed = true;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _operation(AppStrings s, String value) => switch (value) {
    'source_listings' => s.sourceHealthListings,
    'source_book_list' => s.sourceHealthBookList,
    'source_search' => s.search,
    'source_book_details' => s.bookInfo,
    'source_chapters' => s.chapterList,
    'source_chapter_content' => s.sourceHealthContent,
    'source_catalog' => s.sourceHealthCatalog,
    'source_filtered_books' => s.sourceHealthFiltered,
    'source_filters' => s.filters,
    'source_playback' => s.sourceHealthPlayback,
    'source_resolve' => s.sourceHealthResolve,
    'source_stream' => s.sourceHealthStream,
    'source_image' => s.sourceHealthImages,
    'source_discovery' => s.sourceHealthDiscovery,
    _ => s.unknown,
  };

  String _status(AppStrings s, String value) => switch (value) {
    'healthy' => s.sourceHealthHealthy,
    'degraded' => s.sourceHealthDegraded,
    'authentication' => s.sourceHealthAuth,
    'verification' => s.sourceHealthVerify,
    'rateLimited' => s.sourceHealthLimited,
    'outdated' => s.sourceHealthOutdated,
    'unavailable' => s.sourceHealthUnavailable,
    'deprecated' => s.sourceHealthDeprecated,
    'incompatible' => s.sourceHealthIncompatible,
    _ => s.unknown,
  };

  Widget _observation(BuildContext context, SourceHealth row) {
    final s = context.l10n;
    final local = MaterialLocalizations.of(context);
    return ListTile(
      title: Text(_operation(s, row.operation)),
      subtitle: Text(
        [
          _status(s, row.state),
          s.sourceHealthStats(row.attempts, row.failures, row.lastMs),
          s.optionsUpdatedAt(
            local.formatMediumDate(row.updatedAt),
            local.formatTimeOfDay(
              TimeOfDay.fromDateTime(row.updatedAt),
              alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(
                context,
              ),
            ),
          ),
        ].join('\n'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: widget.registry.changes,
    builder: (context, _) {
      if (!_current) return const SizedBox.shrink();
      final s = context.l10n;
      final rows = _rows;
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.md),
        child: SettingsGroup(
          children: [
            ExpansionTile(
              shape: const Border(),
              leading: const Icon(Icons.monitor_heart_outlined),
              title: Text(s.sourceHealth),
              subtitle: Text(s.sourceHealthHint),
              onExpansionChanged: (open) {
                if (open && rows == null) _load();
              },
              children: [
                if (_loading)
                  LinearProgressIndicator(semanticsLabel: s.loading)
                else ...[
                  if (_failed)
                    ListTile(title: Text(s.sourceHealthFailed))
                  else if (rows != null && rows.isEmpty)
                    ListTile(title: Text(s.sourceHealthEmpty))
                  else if (rows != null)
                    for (final row in rows) _observation(context, row),
                  TextButton.icon(
                    onPressed: _load,
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(_failed ? s.retry : s.refresh),
                  ),
                ],
              ],
            ),
          ],
        ),
      );
    },
  );
}
