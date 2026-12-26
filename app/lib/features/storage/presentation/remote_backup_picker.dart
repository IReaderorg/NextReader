part of 'sync_backup_page.dart';

// Record equality ties the selection and comparison reports to the same
// provider revision. A legacy listing or upload receipt has no choice yet.
typedef _DriveCopy = ({DriveFile file, DriveBackupChoice? choice});

int? _driveModified(_DriveCopy copy) {
  final stamp = copy.choice?.modifiedAtMs;
  return stamp != null &&
          stamp >= -8640000000000000 &&
          stamp <= 8640000000000000
      ? stamp
      : null;
}

int? _driveBytes(_DriveCopy copy) {
  final bytes = copy.choice?.bytes;
  return bytes != null && bytes >= 0 ? bytes : null;
}

DateTime? _driveDate(_DriveCopy copy) {
  final stamp = _driveModified(copy);
  return stamp == null ? null : DateTime.fromMillisecondsSinceEpoch(stamp);
}

Iterable<String> _driveMetadata(BuildContext context, _DriveCopy copy) sync* {
  final s = context.l10n;
  final date = _driveDate(copy);
  if (date != null) {
    final labels = MaterialLocalizations.of(context);
    final time = labels.formatTimeOfDay(
      TimeOfDay.fromDateTime(date),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    yield s.communityPair(
      s.lastUpdated,
      s.cloudStamp(labels.formatShortDate(date), time),
    );
  }
  final bytes = _driveBytes(copy);
  if (bytes != null) yield s.pluginSize(s.formatNumber(bytes));
}

enum _DriveOrder {
  provider,
  newest,
  oldest,
  largest,
  smallest;

  String label(AppStrings s) => switch (this) {
    _DriveOrder.provider => s.libraryCareDriveProviderOrder,
    _DriveOrder.newest => s.libraryCareDriveOrder,
    _DriveOrder.oldest => s.libraryCareDriveOldest,
    _DriveOrder.largest => s.libraryCareDriveLargest,
    _DriveOrder.smallest => s.libraryCareDriveSmallest,
  };
}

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

  final List<_DriveCopy> files;
  final Map<_DriveCopy, BackupReport> previews;
  final _DriveCopy? selected;
  final bool busy;
  final Widget Function(int index) row;

  @override
  State<_RemoteBackupPicker> createState() => _RemoteBackupPickerState();
}

class _RemoteBackupPickerState extends State<_RemoteBackupPicker> {
  final _search = TextEditingController();
  _DriveOrder _order = _DriveOrder.provider;
  late List<_DriveOrder> _orders;
  late List<int> _ordered;
  late List<int> _matches;
  late List<DateTime?> _fileDays;
  late List<DateTime> _days;
  DateTime? _day;
  bool _choosingDay = false;

  @override
  void initState() {
    super.initState();
    _indexFiles();
  }

  @override
  void didUpdateWidget(_RemoteBackupPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.files, widget.files)) _indexFiles();
  }

  void _indexFiles() {
    // Use the same local calendar day as the copy label and confirmation.
    // A refresh may leave no matches. Keep the chosen day until cleared.
    _choosingDay = false;
    _fileDays = [
      for (final copy in widget.files)
        if (_driveDate(copy) case final date?)
          DateUtils.dateOnly(date)
        else
          null,
    ];
    _days = _fileDays.whereType<DateTime>().toSet().toList()
      ..sort((a, b) => b.compareTo(a));
    _orders = [
      _DriveOrder.provider,
      if (_days.isNotEmpty) ...[_DriveOrder.newest, _DriveOrder.oldest],
      if (widget.files.any((file) => _driveBytes(file) != null)) ...[
        _DriveOrder.largest,
        _DriveOrder.smallest,
      ],
    ];
    _arrange(_orders.contains(_order) ? _order : _DriveOrder.provider);
  }

  // Sort the bounded listing once per order or listing change. Filtering
  // only narrows these original indexes, including when names repeat.
  void _arrange(_DriveOrder order) {
    _order = order;
    final files = widget.files;
    _ordered = List<int>.generate(
      files.length,
      (index) => index,
      growable: false,
    );
    if (order != _DriveOrder.provider) {
      final byDate = order == _DriveOrder.newest || order == _DriveOrder.oldest;
      final value = byDate ? _driveModified : _driveBytes;
      final descending =
          order == _DriveOrder.newest || order == _DriveOrder.largest;
      _ordered.sort((a, b) {
        final left = value(files[a]);
        final right = value(files[b]);
        if (left == right) return a.compareTo(b);
        if (left == null) return 1;
        if (right == null) return -1;
        return descending ? right.compareTo(left) : left.compareTo(right);
      });
    }
    _filter();
  }

  void _filter() {
    final query = _search.text.trim();
    final name = query.toLowerCase();
    _matches = query.isEmpty && _day == null
        ? _ordered
        : _ordered
              .where((index) {
                if (_day != null && _fileDays[index] != _day) return false;
                if (query.isEmpty) return true;
                final file = widget.files[index].file;
                return file.name.toLowerCase().contains(name) ||
                    file.id.contains(query);
              })
              .toList(growable: false);
  }

  Widget _dayFilter(AppStrings s) {
    final labels = MaterialLocalizations.of(context);
    final days = _days;
    final day = _day;
    void choose(DateTime? value) {
      if (widget.busy || !identical(days, _days)) return;
      setState(() {
        _day = value;
        _choosingDay = false;
        _filter();
      });
    }

    return Column(
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.date_range_outlined),
          title: Text(s.libraryCareDriveModifiedDay),
          subtitle: Text(day == null ? s.all : labels.formatShortDate(day)),
          trailing: day == null
              ? Icon(_choosingDay ? Icons.expand_less : Icons.expand_more)
              : IconButton(
                  tooltip: s.libraryCareDriveClearDay,
                  onPressed: widget.busy ? null : () => choose(null),
                  icon: const Icon(Icons.clear_rounded),
                ),
          enabled: !widget.busy,
          onTap: days.isEmpty
              ? null
              : () {
                  if (widget.busy || !identical(days, _days)) return;
                  FocusScope.of(context).unfocus();
                  setState(() => _choosingDay = !_choosingDay);
                },
        ),
        if (_choosingDay)
          _Rows(
            count: days.length,
            row: (index) {
              final date = days[index];
              return ListTile(
                title: Text(labels.formatShortDate(date)),
                selected: date == day,
                trailing: date == day ? const Icon(Icons.check_rounded) : null,
                enabled: !widget.busy,
                onTap: () => choose(date),
              );
            },
          ),
      ],
    );
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Widget _previous(AppStrings s, _DriveCopy copy, BackupReport report) {
    final file = copy.file;
    final index = widget.files.indexOf(copy);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      selected: copy == widget.selected,
      title: MetadataLabel(file.name, maxLines: 5),
      subtitle: Text(
        [
          if (index >= 0)
            '\u2066${s.formatNumber(index + 1)} / ${s.formatNumber(widget.files.length)}\u2069',
          s.backupDriveId('\u2066${file.id}\u2069'),
          ..._driveMetadata(context, copy),
          s.backupBooks(report.added),
          s.backupAlready(report.duplicates),
          if (report.unavailable > 0) s.backupUnavailable(report.unavailable),
          if (report.quotes > 0) s.backupQuotes(report.quotes),
          if (report.reviews > 0) s.backupReviews(report.reviews),
          if (report.translations > 0)
            s.backupTranslations(report.translations),
        ].join('\n'),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final files = widget.files;
    final row = widget.row;
    final matches = _matches;
    final count = matches.length;
    final selected = widget.selected;
    final filtered = _day != null || _search.text.trim().isNotEmpty;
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
        if (files.length > 1 || _search.text.isNotEmpty || _day != null) ...[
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
                      onPressed: widget.busy
                          ? null
                          : () => setState(() {
                              _search.clear();
                              _filter();
                            }),
                    ),
            ),
          ),
          if (_day != null ||
              _days.length > 1 ||
              (_days.isNotEmpty && _fileDays.contains(null)))
            _dayFilter(s),
          const SizedBox(height: Space.sm),
          Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    s.communityPair(
                      count == 0
                          ? s.noResultsFound
                          : s.settingsResultCount(count),
                      _order.label(s),
                    ),
                  ),
                ),
              ),
              if (files.length > 1 && _orders.length > 1)
                PopupMenuButton<_DriveOrder>(
                  enabled: !widget.busy,
                  tooltip: s.sortBy,
                  icon: const Icon(Icons.sort_rounded),
                  initialValue: _order,
                  itemBuilder: (_) => [
                    for (final order in _orders)
                      CheckedPopupMenuItem(
                        value: order,
                        checked: order == _order,
                        child: Text(order.label(s)),
                      ),
                  ],
                  onSelected: (order) {
                    if (!mounted ||
                        widget.busy ||
                        !identical(files, widget.files) ||
                        order == _order ||
                        !_orders.contains(order)) {
                      return;
                    }
                    setState(() => _arrange(order));
                  },
                ),
            ],
          ),
          if (selected != null &&
              filtered &&
              !matches.any((i) => files[i] == selected))
            Semantics(
              liveRegion: true,
              child: Text(s.libraryCareDriveSelectionHidden),
            ),
          if (_order != _DriveOrder.provider || filtered)
            Text(
              s.libraryCareDriveNumbers,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
        if (count > 0)
          KeyedSubtree(
            key: ValueKey((_order, _search.text, _day)),
            child: _Rows(count: count, row: (index) => row(matches[index])),
          ),
      ],
    );
  }
}
