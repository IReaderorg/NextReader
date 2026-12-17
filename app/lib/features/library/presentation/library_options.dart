import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../settings.dart';
import '../domain/library.dart';

typedef LibraryOptions = ({ShelfFilter filter, Order order});

class LibraryOptionsSheet extends StatefulWidget {
  const LibraryOptionsSheet({
    super.key,
    required this.options,
    required this.settings,
  });
  final LibraryOptions options;
  final ReadingPreferences settings;
  @override
  State<LibraryOptionsSheet> createState() => _LibraryOptionsSheetState();
}

class _LibraryOptionsSheetState extends State<LibraryOptionsSheet> {
  late ShelfFilter filter = widget.options.filter;
  late Order order = widget.options.order;
  late ShelfLayout layout = widget.settings.layout;
  late int columns = widget.settings.columns;

  Widget _choices<T>(
    T value,
    Map<T, String> choices,
    ValueChanged<T> onChanged,
  ) => Column(
    children: [
      for (final entry in choices.entries)
        ListTile(
          title: Text(entry.value),
          selected: entry.key == value,
          leading: Icon(
            entry.key == value
                ? Icons.radio_button_checked_rounded
                : Icons.radio_button_off_rounded,
          ),
          onTap: () => setState(() => onChanged(entry.key)),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const TabBar(
            tabs: [
              Tab(text: 'Filter'),
              Tab(text: 'Sort'),
              Tab(text: 'Display'),
            ],
          ),
          Flexible(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 354),
              child: TabBarView(
                children: [
                  SingleChildScrollView(
                    child: _choices(filter, const {
                      ShelfFilter.all: 'All',
                      ShelfFilter.reading: 'Reading',
                      ShelfFilter.unread: 'Unread',
                      ShelfFilter.finished: 'Finished',
                      ShelfFilter.favorites: 'Favorites',
                    }, (value) => filter = value),
                  ),
                  SingleChildScrollView(
                    child: _choices(order, const {
                      Order.recent: 'Last Read',
                      Order.title: 'Title',
                      Order.author: 'Author',
                      Order.progress: 'Progress',
                    }, (value) => order = value),
                  ),
                  ListView(
                    children: [
                      _choices(layout, const {
                        ShelfLayout.compact: 'Compact Layout',
                        ShelfLayout.comfortable: 'Comfortable Layout',
                        ShelfLayout.cover: 'Cover only',
                        ShelfLayout.list: 'List Layout',
                      }, (value) => layout = value),
                      if (layout != ShelfLayout.list)
                        Padding(
                          padding: Space.gutter,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Columns · ${columns == 0 ? 'Automatic' : columns}',
                              ),
                              Slider(
                                min: 0,
                                max: 8,
                                divisions: 8,
                                value: columns.toDouble(),
                                onChanged: (value) =>
                                    setState(() => columns = value.round()),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: Space.sheet,
            child: Row(
              children: [
                TextButton(
                  onPressed: () => setState(() {
                    filter = ShelfFilter.all;
                    order = Order.recent;
                    layout = ShelfLayout.compact;
                    columns = 0;
                  }),
                  child: const Text('Reset'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () {
                    widget.settings.update(layout: layout, columns: columns);
                    Navigator.pop(context, (filter: filter, order: order));
                  },
                  child: const Text('Apply'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
