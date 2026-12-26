part of 'offline_media_page.dart';

// Display values only. Two matching titles never establish playback identity.
enum _ShelfField {
  title,
  season,
  language,
  edition;

  Object? value(OfflineEdition? details) {
    if (this == season) return details?.episode.season;
    final text = (switch (this) {
      _ShelfField.title => details?.episode.workTitle,
      _ShelfField.language => details?.language,
      _ShelfField.edition => details?.edition,
      _ShelfField.season => null,
    })?.trim();
    return text == null || text.isEmpty ? null : text;
  }

  String label(AppStrings s) => switch (this) {
    _ShelfField.title => s.title,
    _ShelfField.season => s.listeningShelfSeason,
    _ShelfField.language => s.language,
    _ShelfField.edition => s.listeningShelfEdition,
  };

  String display(AppStrings s, Object entry) =>
      entry is int ? s.videoSeason(s.formatNumber(entry)) : entry as String;
}

Map<_ShelfField, List<Object>> _shelfOptions(
  List<MediaFile> items,
  Map<String, OfflineEdition> details,
) {
  if (items.length < 2 || details.isEmpty) return const {};
  final options = <_ShelfField, List<Object>>{};
  for (final field in _ShelfField.values) {
    final values = {for (final item in items) field.value(details[item.id])};
    if (values.length < 2) continue;
    final choices = values.whereType<Object>().toList()
      ..sort(
        (a, b) => a is int && b is int
            ? a.compareTo(b)
            : (a as String).compareTo(b as String),
      );
    options[field] = choices;
  }
  return options;
}

// On transfer polls only the received count of a running download may
// change in place. Ready files omit their history on these polls.
bool _sameShelfRows(List<MediaFile>? old, List<MediaFile> next) {
  if (old == null || old.length != next.length) return false;
  for (var i = 0; i < next.length; i++) {
    final a = old[i], b = next[i];
    if (a == b) continue;
    if (a.id != b.id ||
        a.state != b.state ||
        a.issue != b.issue ||
        a.audioOnly != b.audioOnly ||
        a.hasTimeline != b.hasTimeline ||
        a.title != b.title ||
        a.quality != b.quality ||
        a.format != b.format ||
        a.subtitle != b.subtitle ||
        a.total != b.total ||
        (a.state != FileState.downloading && a.received != b.received)) {
      return false;
    }
    if (b.state == FileState.ready && b.resumeMs == 0 && b.durationMs == 0) {
      continue;
    }
    if (a.resumeMs != b.resumeMs || a.durationMs != b.durationMs) return false;
  }
  return true;
}

class _ShelfFieldPicker extends StatefulWidget {
  const _ShelfFieldPicker(
    this.field,
    this.options,
    this.selected,
    this.onRoute,
  );
  final _ShelfField field;
  final List<Object> options;
  final Object? selected;
  final ValueChanged<ModalRoute<dynamic>?> onRoute;

  @override
  State<_ShelfFieldPicker> createState() => _ShelfFieldPickerState();
}

class _ShelfFieldPickerState extends State<_ShelfFieldPicker> {
  final _search = TextEditingController();
  Locale? _locale;
  List<String> _keys = const [];
  List<int>? _matches;

  bool get _searchable => widget.options.length >= 6;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.onRoute(ModalRoute.of(context));
    final s = context.l10n;
    if (!_searchable || _locale == s.locale) return;
    _locale = s.locale;
    // Only index this sheet's distinct choices. Accept both the localized
    // season label and a season number typed on a Latin keyboard.
    _keys = [
      for (final option in widget.options)
        [
          widget.field.display(s, option),
          if (option is int) option.toString(),
        ].join(' ').toLowerCase(),
    ];
    _filter();
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    final terms = query.split(RegExp(r'\s+'));
    _matches = query.isEmpty
        ? null
        : [
            for (final (slot, text) in _keys.indexed)
              if (terms.every(text.contains)) slot,
          ];
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Widget _header(AppStrings s) {
    final selected = widget.selected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: Text(
            widget.field.label(s),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          subtitle: !_searchable || selected == null
              ? null
              : Text(
                  s.readerOptionValue(
                    s.offlineCurrentSelection,
                    '\u2068${widget.field.display(s, selected)}\u2069',
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: const CloseButton(),
        ),
        if (_searchable)
          TextField(
            controller: _search,
            maxLength: 100,
            textInputAction: TextInputAction.search,
            onChanged: (_) => setState(_filter),
            onTapOutside: (_) => FocusScope.of(context).unfocus(),
            decoration: InputDecoration(
              isDense: true,
              counterText: '',
              labelText: s.search,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: s.clearSearch,
                      icon: const Icon(Icons.close_rounded),
                      onPressed: () {
                        _search.clear();
                        setState(_filter);
                      },
                    ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final matches = _matches;
    final count = matches?.length ?? widget.options.length;
    return ListView.builder(
      padding: Space.sheet,
      shrinkWrap: true,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: 2 + (count == 0 ? 1 : count),
      itemBuilder: (context, index) {
        if (index == 0) return _header(s);
        if (index == 2 && count == 0) {
          return Semantics(
            liveRegion: true,
            child: Text(s.noMatchesFound, textAlign: TextAlign.center),
          );
        }
        // All always returns -1. Every other row returns its original slot.
        final slot = index == 1 ? -1 : matches?[index - 2] ?? index - 2;
        final value = slot < 0 ? null : widget.options[slot];
        final active = widget.selected == value;
        final label = value == null ? s.all : widget.field.display(s, value);
        return ListTile(
          key: ValueKey(slot),
          title: Tooltip(
            message: label,
            excludeFromSemantics: true,
            child: MetadataLabel(label, maxLines: 3),
          ),
          selected: active,
          trailing: active ? const Icon(Icons.check_rounded) : null,
          onTap: () {
            if (ModalRoute.isCurrentOf(context) == true &&
                identical(matches, _matches)) {
              Navigator.pop(context, slot);
            }
          },
        );
      },
    );
  }
}
