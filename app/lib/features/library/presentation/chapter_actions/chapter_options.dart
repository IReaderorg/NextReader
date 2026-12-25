import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../book_options.dart';
import 'chapter_view.dart';

String filterLabel(AppStrings strings, ChapterFilter filter) =>
    switch (filter) {
      ChapterFilter.unread => strings.unread,
      ChapterFilter.downloaded => strings.downloaded,
      ChapterFilter.bookmarked => strings.bookmarked,
      ChapterFilter.read => strings.read,
      ChapterFilter.duplicate => strings.chapterFilterDuplicates,
      ChapterFilter.locked => strings.chapterFilterLocked,
    };

Future<ChapterView?> chapterOptions(BuildContext context, ChapterView view) =>
    sheet<ChapterView>(context, _Options(view));

class _Options extends StatefulWidget {
  const _Options(this.initial);
  final ChapterView initial;
  @override
  State<_Options> createState() => _OptionsState();
}

class _OptionsState extends State<_Options> {
  late ChapterView view = widget.initial;

  Widget _choice(String label, bool selected, ChapterView next) =>
      BookChoiceTile(
        title: label,
        selected: selected,
        onTap: () => setState(() => view = next),
      );

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final orders = {
      ChapterOrder.source: strings.sortBySourceOrder,
      ChapterOrder.number: strings.chapterNumber,
      ChapterOrder.fetched: strings.shelfDateFetched,
      ChapterOrder.uploaded: strings.bookDateUploaded,
      ChapterOrder.title: strings.title,
      ChapterOrder.bookmarked: strings.bookmarked,
      ChapterOrder.read: strings.read,
    };
    return BookOptions(
      filters: [
        for (final item in ChapterFilter.values)
          BookFilterTile(
            title: filterLabel(strings, item),
            state: view.filters[item],
            onTap: () => setState(() => view = view.toggle(item)),
          ),
      ],
      sorting: [
        _choice(
          strings.ascending,
          !view.descending,
          view.copyWith(descending: false),
        ),
        _choice(
          strings.descending,
          view.descending,
          view.copyWith(descending: true),
        ),
        const Divider(),
        for (final order in orders.entries)
          _choice(
            order.value,
            view.order == order.key,
            view.copyWith(order: order.key),
          ),
      ],
      display: [
        _choice(
          strings.sourceTitle,
          !view.numbersOnly,
          view.copyWith(numbersOnly: false),
        ),
        _choice(
          strings.chapterNumber,
          view.numbersOnly,
          view.copyWith(numbersOnly: true),
        ),
      ],
      onReset: () => setState(() => view = const ChapterView()),
      onApply: () => Navigator.pop(context, view),
      applyLabel: strings.done,
    );
  }
}

class ChapterTools extends StatelessWidget {
  const ChapterTools({
    super.key,
    required this.view,
    required this.search,
    required this.searchFocus,
    required this.onSearch,
    this.visibleCount,
    this.totalCount,
    this.onSubmit,
    required this.onQuery,
    required this.onView,
    required this.onDownload,
    required this.onLocate,
    this.onFirstUnread,
    required this.active,
  });
  final ChapterView view;
  final TextEditingController? search;
  final FocusNode searchFocus;
  final VoidCallback onSearch;
  final int? visibleCount, totalCount;
  final ValueChanged<String>? onSubmit;
  final ValueChanged<String> onQuery;
  final ValueChanged<ChapterView> onView;
  final VoidCallback? onDownload, onLocate, onFirstUnread;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final hasQuery = search?.text.isNotEmpty ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  strings.chapters,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (visibleCount case final count?)
                  Text(
                    totalCount != null && count != totalCount
                        ? strings.chapterRatio(count, totalCount!)
                        : strings.bookCount(count),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            Wrap(
              children: [
                if (onDownload != null)
                  IconButton.filledTonal(
                    style: IconButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: Space.control,
                      ),
                    ),
                    tooltip: strings.downloadChapters,
                    icon: const Icon(Icons.download_outlined),
                    onPressed: active ? onDownload : null,
                  ),
                IconButton.filledTonal(
                  tooltip: search == null
                      ? strings.searchChapters
                      : strings.closeSearch,
                  isSelected: search != null,
                  icon: const Icon(Icons.search),
                  onPressed: active ? onSearch : null,
                ),
                if (onLocate != null)
                  IconButton.filledTonal(
                    tooltip: strings.findCurrentChapter,
                    icon: const Icon(Icons.location_on_rounded),
                    onPressed: active ? onLocate : null,
                  ),
                if (onFirstUnread != null)
                  IconButton.filledTonal(
                    tooltip: strings.bookJumpFirstUnread,
                    icon: const Icon(Icons.mark_chat_unread_outlined),
                    onPressed: active ? onFirstUnread : null,
                  ),
                IconButton.filledTonal(
                  tooltip: strings.filterAndSort,
                  isSelected: view.filters.isNotEmpty,
                  icon: const Icon(Icons.sort_rounded),
                  onPressed: !active
                      ? null
                      : () async {
                          final change = await chapterOptions(context, view);
                          if (context.mounted && change != null) onView(change);
                        },
                ),
              ],
            ),
          ],
        ),
        const Divider(),
        if (view.filters.isNotEmpty)
          Wrap(
            spacing: Space.sm,
            children: [
              for (final filter in view.filters.entries)
                InputChip(
                  label: Text(
                    [
                      if (!filter.value) strings.hide,
                      filterLabel(strings, filter.key),
                    ].join(' '),
                  ),
                  onDeleted: active
                      ? () => onView(view.without(filter.key))
                      : null,
                ),
            ],
          ),
        if (search != null)
          TextField(
            controller: search,
            focusNode: searchFocus,
            textInputAction: TextInputAction.search,
            autofocus: true,
            enabled: active,
            onChanged: onQuery,
            onSubmitted: onSubmit,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search),
              hintText: strings.searchChapters,
              hintMaxLines: 4,
              suffixIcon: IconButton(
                tooltip: hasQuery ? strings.clearSearch : strings.close,
                icon: const Icon(Icons.close),
                onPressed: !active
                    ? null
                    : !hasQuery
                    ? onSearch
                    : () {
                        search!.clear();
                        onQuery('');
                        searchFocus.requestFocus();
                      },
              ),
            ),
          ),
      ],
    );
  }
}
