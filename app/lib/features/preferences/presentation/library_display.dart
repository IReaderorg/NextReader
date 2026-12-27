import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../library/domain/shelf/shelf_view.dart';

extension ShelfLayoutText on ShelfLayout {
  String title(AppStrings strings) => switch (this) {
    ShelfLayout.compact => strings.compactLayout,
    ShelfLayout.comfortable => strings.comfortableLayout,
    ShelfLayout.cover => strings.coverOnlyLayout,
    ShelfLayout.list => strings.listLayout,
  };
}

/// The library sheet stages changes until Apply. The full settings page
/// persists the same events directly. A slider drag emits one change.
class LibraryDisplayControls extends StatefulWidget {
  const LibraryDisplayControls({
    super.key,
    required this.layout,
    required this.columns,
    required this.landscapeColumns,
    required this.onLandscapeColumnsChanged,
    required this.onLayoutChanged,
    required this.onColumnsChanged,
  });
  final ShelfLayout layout;
  final int columns, landscapeColumns;
  final ValueChanged<int> onLandscapeColumnsChanged;
  final ValueChanged<ShelfLayout> onLayoutChanged;
  final ValueChanged<int> onColumnsChanged;

  @override
  State<LibraryDisplayControls> createState() => _LibraryDisplayControlsState();
}

class _LibraryDisplayControlsState extends State<LibraryDisplayControls> {
  int? _preview;
  Orientation? _override;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final orientation = MediaQuery.orientationOf(context);
    if (_physical != orientation) {
      _physical = orientation;
      _override = null;
      _preview = null;
    }
  }

  Orientation? _physical;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final orientation = _override ?? MediaQuery.orientationOf(context);
    final landscape = orientation == Orientation.landscape;
    final size = MediaQuery.sizeOf(context);
    final width = landscape ? size.longestSide : size.shortestSide;
    final columns =
        _preview ?? (landscape ? widget.landscapeColumns : widget.columns);
    final colors = Theme.of(context).colorScheme;
    String title(Orientation value) => value == Orientation.landscape
        ? strings.shelfGridLandscape
        : strings.shelfGridPortrait;
    String count(int n) => n == 0
        ? strings.shelfGridAuto(
            strings.formatNumber(Space.gridColumns(width, 0)),
          )
        : strings.formatNumber(n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        RadioGroup<ShelfLayout>(
          groupValue: widget.layout,
          onChanged: (value) {
            if (value != null && value != widget.layout) {
              _preview = null;
              widget.onLayoutChanged(value);
            }
          },
          child: Column(
            children: [
              for (final layout in ShelfLayout.values)
                RadioListTile<ShelfLayout>(
                  secondary: Icon(switch (layout) {
                    ShelfLayout.compact => Icons.grid_view_rounded,
                    ShelfLayout.comfortable => Icons.view_agenda_rounded,
                    ShelfLayout.list => Icons.view_list_rounded,
                    ShelfLayout.cover => Icons.image_rounded,
                  }),
                  title: Text(layout.title(strings)),
                  value: layout,
                  controlAffinity: ListTileControlAffinity.trailing,
                  selected: layout == widget.layout,
                  selectedTileColor: colors.surfaceContainerLow,
                  shape: const RoundedRectangleBorder(
                    borderRadius: Space.control,
                  ),
                ),
            ],
          ),
        ),
        if (widget.layout != ShelfLayout.list)
          Padding(
            padding: Space.gutter,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  strings.columns,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: Space.xs),
                OverflowBar(
                  alignment: MainAxisAlignment.spaceBetween,
                  overflowAlignment: OverflowBarAlignment.start,
                  spacing: Space.sm,
                  overflowSpacing: Space.xs,
                  children: [
                    // Keep the menu's hit target separate from the layout
                    // radios and column count in web accessibility mode.
                    Semantics(
                      container: true,
                      child: PopupMenuButton<Orientation>(
                        tooltip: title(orientation),
                        initialValue: orientation,
                        onSelected: (value) => setState(() {
                          _preview = null;
                          _override = value;
                        }),
                        itemBuilder: (_) => [
                          for (final item in Orientation.values)
                            CheckedPopupMenuItem(
                              value: item,
                              checked: orientation == item,
                              child: Text(title(item)),
                            ),
                        ],
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minHeight: Space.target,
                          ),
                          child: Wrap(
                            spacing: Space.xs,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Icon(
                                landscape
                                    ? Icons.stay_current_landscape_rounded
                                    : Icons.stay_current_portrait_rounded,
                              ),
                              Text(title(orientation)),
                              const Icon(Icons.arrow_drop_down_rounded),
                            ],
                          ),
                        ),
                      ),
                    ),
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.secondaryContainer,
                        borderRadius: BorderRadius.circular(Space.sm),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                          vertical: Space.xs,
                        ),
                        child: Text(
                          count(columns),
                          style: TextStyle(color: colors.onSecondaryContainer),
                        ),
                      ),
                    ),
                  ],
                ),
                Slider(
                  min: 0,
                  max: 8,
                  divisions: 8,
                  value: columns.toDouble(),
                  semanticFormatterCallback: (v) => strings.shelfGridColumns(
                    count(v.round()),
                    title(orientation),
                  ),
                  onChanged: (v) {
                    if (v.round() != columns) {
                      setState(() => _preview = v.round());
                    }
                  },
                  onChangeEnd: (v) {
                    setState(() => _preview = null);
                    if (v.round() ==
                        (landscape
                            ? widget.landscapeColumns
                            : widget.columns)) {
                      return;
                    }
                    if (landscape) {
                      widget.onLandscapeColumnsChanged(v.round());
                    } else {
                      widget.onColumnsChanged(v.round());
                    }
                  },
                ),
              ],
            ),
          ),
      ],
    );
  }
}

Map<ShelfOrder, String> libraryOrders(AppStrings s) => {
  ShelfOrder.title: s.title,
  ShelfOrder.lastRead: s.lastRead,
  ShelfOrder.lastUpdated: s.lastUpdated,
  ShelfOrder.unread: s.unread,
  ShelfOrder.dateAdded: s.dateAdded,
  ShelfOrder.dateFetched: s.shelfDateFetched,
  ShelfOrder.total: s.totalChapters,
  ShelfOrder.source: s.source,
  ShelfOrder.author: s.author,
  ShelfOrder.progress: s.progress,
};

List<Widget> libraryBadgeControls(
  AppStrings s,
  Widget Function(ShelfDisplay flag, String title) toggle,
) => [
  toggle(ShelfDisplay.total, s.totalChapters),
  toggle(ShelfDisplay.read, s.readChapters),
  toggle(ShelfDisplay.unread, s.unreadChapters),
  toggle(ShelfDisplay.downloaded, s.downloadedChapters),
  toggle(ShelfDisplay.shortcut, s.goToLastChapter),
  toggle(ShelfDisplay.local, s.bookLocal),
  toggle(ShelfDisplay.language, s.language),
];
