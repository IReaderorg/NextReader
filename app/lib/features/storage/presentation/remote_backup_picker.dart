part of 'sync_backup_page.dart';

/// Filter the combined Drive listing without changing the indexes used for
/// review. Names can repeat, including across provider pages.
class _RemoteBackupPicker extends StatefulWidget {
  const _RemoteBackupPicker({
    super.key,
    required this.files,
    required this.previews,
    required this.selected,
    required this.busy,
    required this.row,
  });

  final List<DriveFile> files;
  final Map<DriveFile, BackupReport> previews;
  final DriveFile? selected;
  final bool busy;
  final Widget Function(int index) row;

  @override
  State<_RemoteBackupPicker> createState() => _RemoteBackupPickerState();
}

class _RemoteBackupPickerState extends State<_RemoteBackupPicker> {
  final _search = TextEditingController();
  List<int>? _matches;

  @override
  void didUpdateWidget(_RemoteBackupPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.files, widget.files)) _filter();
  }

  void _filter() {
    final query = _search.text.trim();
    final name = query.toLowerCase();
    _matches = query.isEmpty
        ? null
        : [
            for (final (index, file) in widget.files.indexed)
              if (file.name.toLowerCase().contains(name) ||
                  file.id.contains(query))
                index,
          ];
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Widget _previous(AppStrings s, DriveFile file, BackupReport report) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      selected: file == widget.selected,
      title: MetadataLabel(file.name, maxLines: 5),
      subtitle: Text([
        s.backupDriveId('\u2066${file.id}\u2069'),
        s.backupBooks(report.added),
        s.backupAlready(report.duplicates),
        if (report.unavailable > 0) s.backupUnavailable(report.unavailable),
        if (report.quotes > 0) s.backupQuotes(report.quotes),
        if (report.reviews > 0) s.backupReviews(report.reviews),
        if (report.translations > 0) s.backupTranslations(report.translations),
      ].join('\n')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final matches = _matches;
    final count = matches?.length ?? widget.files.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.files.length > 1 || widget.previews.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(s.libraryCareDriveCompare),
            children: [
              Text(s.libraryCareDriveCounts),
              for (final entry in widget.previews.entries)
                _previous(s, entry.key, entry.value),
            ],
          ),
        if (widget.files.length > 1 || _search.text.isNotEmpty) ...[
          const SizedBox(height: Space.md),
          TextField(
            controller: _search,
            enabled: !widget.busy,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(_filter),
            decoration: InputDecoration(
              labelText: s.libraryCareDriveFilter,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: s.clearSearch,
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: widget.busy ? null : () => setState(() {
                        _search.clear();
                        _filter();
                      }),
                    ),
            ),
          ),
          const SizedBox(height: Space.sm),
          Semantics(
            liveRegion: true,
            child: Text(count == 0
                ? s.noResultsFound
                : s.communityPair(s.settingsResultCount(count), s.libraryCareDriveOrder)),
          ),
        ],
        if (count > 0)
          KeyedSubtree(
            key: ValueKey(_search.text),
            child: _Rows(
              count: count,
              row: (index) => widget.row(matches?[index] ?? index),
            ),
          ),
      ],
    );
  }
}
