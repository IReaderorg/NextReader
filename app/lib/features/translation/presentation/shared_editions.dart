part of 'shared_chapter.dart';

Widget _editionAuthor(
  BuildContext context,
  SharedEdition edition,
  bool showBadge,
) => Wrap(
  spacing: Space.sm,
  runSpacing: Space.xs,
  crossAxisAlignment: WrapCrossAlignment.center,
  children: [
    Text(edition.engine),
    if (edition.contributor.trim().isNotEmpty)
      if (showBadge)
        Chip(
          avatar: Icon(
            Icons.edit_note_rounded,
            semanticLabel: context.l10n.sharingName,
          ),
          label: Text(edition.contributor, softWrap: true),
        )
      else
        Text(edition.contributor),
  ],
);

class _SharedEditions extends StatefulWidget {
  const _SharedEditions({
    super.key,
    required this.results,
    required this.language,
    required this.preview,
    required this.showBadge,
    required this.onPreview,
  });

  final List<SharedEdition> results;
  final String language;
  final SharedEdition? preview;
  final bool showBadge;
  final ValueChanged<SharedEdition>? onPreview;

  @override
  State<_SharedEditions> createState() => _SharedEditionsState();
}

class _SharedEditionsState extends State<_SharedEditions>
    with AutomaticKeepAliveClientMixin {
  static const _pageSize = 12;
  final _query = TextEditingController();
  String _filter = '';
  int _start = 0;
  late List<SharedEdition> _matches = widget.results;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  // The parent gives each successful lookup its own key. Preview and busy
  // updates retain the same list, including its original server ordering.
  void _search(String value) {
    final filter = value.trim().toLowerCase();
    if (filter == _filter) return;
    setState(() {
      _filter = filter;
      _start = 0;
      _matches = filter.isEmpty
          ? widget.results
          : widget.results
                .where((edition) {
                  return edition.contributor.toLowerCase().contains(filter) ||
                      edition.engine.toLowerCase().contains(filter) ||
                      edition.from.toLowerCase().contains(filter) ||
                      edition.to.toLowerCase().contains(filter);
                })
                .toList(growable: false);
    });
  }

  void _page(int start) {
    if (start < 0 || start >= _matches.length) return;
    FocusScope.of(context).unfocus();
    setState(() => _start = start);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Scrollable.ensureVisible(context);
      }
    });
  }

  bool _selected(SharedEdition edition) {
    // Downloading can change public statistics without changing the edition.
    final preview = widget.preview;
    return preview != null &&
        preview.id == edition.id &&
        preview.engine == edition.engine &&
        preview.from == edition.from &&
        preview.to == edition.to &&
        preview.contributor == edition.contributor;
  }

  Widget _row(SharedEdition edition) {
    final s = context.l10n;
    final selected = _selected(edition);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      selected: selected,
      selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
      selectedColor: Theme.of(context).colorScheme.onSecondaryContainer,
      title: _editionAuthor(context, edition, widget.showBadge),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(s.readingRuleLanguagePair(edition.from, edition.to)),
          Text(
            s.sharingStats(
              edition.rating.toStringAsFixed(1),
              s.formatNumber(edition.downloads),
            ),
          ),
          if (selected) Text(s.selected),
        ],
      ),
      trailing: selected
          ? const Icon(Icons.check_circle_outline)
          : Icon(Icons.visibility_outlined, semanticLabel: s.sharingPreview),
      onTap: selected || widget.onPreview == null
          ? null
          : () {
              if (!_selected(edition)) widget.onPreview?.call(edition);
            },
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = context.l10n;
    if (widget.results.isEmpty) {
      return Semantics(
        liveRegion: true,
        child: Text(s.sharingNoMatch(widget.language)),
      );
    }
    final end = (_start + _pageSize).clamp(0, _matches.length);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.results.length > 1) ...[
          const SizedBox(height: Space.md),
          TextField(
            controller: _query,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.search,
            onChanged: _search,
            decoration: InputDecoration(
              labelText: s.search,
              helperText: s.libraryCareEditionSearch,
              helperMaxLines: 5,
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _query,
                builder: (context, value, _) => value.text.isEmpty
                    ? const SizedBox.shrink()
                    : IconButton(
                        tooltip: s.clearSearch,
                        icon: const Icon(Icons.clear_rounded),
                        onPressed: () {
                          _query.clear();
                          _search('');
                        },
                      ),
              ),
            ),
          ),
          const SizedBox(height: Space.sm),
        ],
        Semantics(
          liveRegion: true,
          child: Text(
            s.libraryCareEditionRange(
              s.formatNumber(_matches.isEmpty ? 0 : _start + 1),
              s.formatNumber(end),
              s.formatNumber(_matches.length),
              s.formatNumber(widget.results.length),
            ),
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ),
        if (_matches.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.md),
            child: Text(s.noMatchesFound),
          ),
        for (var index = _start; index < end; index++) _row(_matches[index]),
        if (_matches.length > _pageSize)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: [
              TextButton(
                onPressed: _start == 0 ? null : () => _page(_start - _pageSize),
                child: Text(s.optionsPrevious),
              ),
              Text(s.savedMediaPage(_start ~/ _pageSize + 1)),
              TextButton(
                onPressed: end == _matches.length ? null : () => _page(end),
                child: Text(s.next),
              ),
            ],
          ),
      ],
    );
  }
}
