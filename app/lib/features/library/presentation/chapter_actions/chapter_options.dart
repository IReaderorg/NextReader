import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/l10n/app_strings.dart';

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

String _orderLabel(AppStrings strings, ChapterOrder order) => switch (order) {
  ChapterOrder.source => strings.sortBySourceOrder,
  ChapterOrder.number => strings.chapterNumber,
  ChapterOrder.fetched => strings.shelfDateFetched,
  ChapterOrder.uploaded => strings.bookDateUploaded,
  ChapterOrder.title => strings.title,
  ChapterOrder.bookmarked => strings.bookmarked,
  ChapterOrder.read => strings.read,
};

enum ChapterViewAction { apply, saveDefault, useDefault }

typedef ChapterViewChoice = ({ChapterViewAction action, ChapterView view});

Future<ChapterViewChoice?> chapterOptions(
  BuildContext context,
  ChapterView view, {
  ChapterView? defaults,
  bool hasOverride = false,
}) => sheet<ChapterViewChoice>(context, _Options(view, defaults, hasOverride));

class _Options extends StatefulWidget {
  const _Options(this.initial, this.defaults, this.hasOverride);
  final ChapterView initial;
  final ChapterView? defaults;
  final bool hasOverride;
  @override
  State<_Options> createState() => _OptionsState();
}

class _OptionsState extends State<_Options> {
  late ChapterView view = widget.initial;

  Future<void> _defaults(ChapterViewAction action) async {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final save = action == ChapterViewAction.saveDefault;
    final chosen = save ? view.copyWith(filters: const {}) : widget.defaults!;
    final s = context.l10n;
    final label = save
        ? s.bookFlowSaveChapterDefaults
        : s.bookFlowUseChapterDefaults;
    final approved = await confirmReaderAction(
      context,
      label,
      s.bookFlowChapterDefaultsReview(
        _orderLabel(s, chosen.order),
        chosen.descending ? s.descending : s.ascending,
        chosen.numbersOnly ? s.chapterNumber : s.sourceTitle,
      ),
      action: label,
    );
    if (approved && mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.pop(context, (action: action, view: chosen));
    }
  }

  Widget _choice(String label, bool selected, ChapterView next) =>
      BookChoiceTile(
        title: label,
        selected: selected,
        onTap: () => setState(() => view = next),
      );

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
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
        for (final order in ChapterOrder.values) ...[
          _choice(
            _orderLabel(strings, order),
            view.order == order,
            view.copyWith(order: order),
          ),
          if (view.order == order &&
              (order == ChapterOrder.number ||
                  order == ChapterOrder.fetched ||
                  order == ChapterOrder.uploaded))
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.lg,
                vertical: Space.xs,
              ),
              child: Text(
                strings.bookFlowMissingSortLast,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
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
        if (widget.defaults != null) ...[
          const Divider(),
          ActionTile(
            icon: Icons.save_outlined,
            title: strings.bookFlowSaveChapterDefaults,
            subtitle: strings.bookFlowSaveChapterDefaultsHint,
            onTap: () => _defaults(ChapterViewAction.saveDefault),
          ),
          if (widget.hasOverride)
            ActionTile(
              icon: Icons.restore_rounded,
              title: strings.bookFlowUseChapterDefaults,
              subtitle: strings.bookFlowUseChapterDefaultsHint,
              onTap: () => _defaults(ChapterViewAction.useDefault),
            ),
        ],
      ],
      onReset: () => setState(() => view = const ChapterView()),
      onApply: () {
        if (ModalRoute.of(context)?.isCurrent != true) return;
        Navigator.pop(context, (action: ChapterViewAction.apply, view: view));
      },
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
    this.onOptions,
    required this.onDownload,
    required this.onLocate,
    this.onFirstUnread,
    this.onJump,
    required this.active,
    this.editingDuringRefresh = false,
  });
  final ChapterView view;
  final TextEditingController? search;
  final FocusNode searchFocus;
  final VoidCallback onSearch;
  final int? visibleCount, totalCount;
  final ValueChanged<String>? onSubmit;
  final ValueChanged<String> onQuery;
  final ValueChanged<ChapterView> onView;
  final VoidCallback? onOptions;
  final VoidCallback? onDownload, onLocate, onFirstUnread, onJump;
  final bool active, editingDuringRefresh;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final customOrder = view.order != ChapterOrder.source || view.descending;
    final customView =
        view.filters.isNotEmpty || customOrder || view.numbersOnly;
    final unreadLabel = customOrder || search != null || view.filters.isNotEmpty
        ? strings.bookFlowFirstVisibleUnread
        : strings.bookJumpFirstUnread;
    final downloadLabel =
        customOrder || search != null || view.filters.isNotEmpty
        ? '${strings.downloadChapters}\n${strings.bookFlowTransferScope}'
        : strings.downloadChapters;

    Widget tool(
      String label,
      IconData icon,
      VoidCallback? action, {
      bool? selected,
      bool squircle = false,
      double size = 38,
    }) {
      final isSelected = selected == true;
      return IconButton(
        tooltip: label,
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: BoxConstraints(
          minWidth: size,
          minHeight: size,
          maxWidth: size,
          maxHeight: size,
        ),
        style: IconButton.styleFrom(
          backgroundColor: isSelected
              ? colors.primaryContainer
              : colors.surfaceContainerHigh,
          foregroundColor: isSelected
              ? colors.onPrimaryContainer
              : colors.onSurfaceVariant,
          shape: squircle
              ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(10))
              : const CircleBorder(),
          tapTargetSize: MaterialTapTargetSize.padded,
        ),
        icon: Icon(icon, size: 20),
        isSelected: selected,
        onPressed: active ? action : null,
      );
    }

    return LayoutBuilder(
      builder: (context, bounds) {
        final compact = bounds.maxWidth < 520;
        final tight = bounds.maxWidth < 340;
        final buttonSize = tight ? 36.0 : 38.0;
        final gap = tight ? 4.0 : 6.0;
        final hasOverflow =
            compact && (onFirstUnread != null || onJump != null);

        final heading = Semantics(
          header: true,
          liveRegion: search != null || view.filters.isNotEmpty,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                strings.chapters,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (visibleCount case final count?)
                Text(
                  totalCount != null && count != totalCount
                      ? strings.chapterRatio(count, totalCount!)
                      : strings.appHomeChapters(count),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        );

        // Keep Search and Filter adjacent as an atomic pair even when wrapping.
        final searchAndFilter = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            tool(
              search == null ? strings.searchChapters : strings.closeSearch,
              search == null ? Icons.search_rounded : Icons.search_off_rounded,
              onSearch,
              selected: search != null,
              size: buttonSize,
            ),
            SizedBox(width: gap),
            tool(
              strings.filterAndSort,
              Icons.tune_rounded,
              onOptions ??
                  () async {
                    final change = await chapterOptions(context, view);
                    if (context.mounted && change != null) {
                      onView(change.view);
                    }
                  },
              selected: customView,
              size: buttonSize,
            ),
          ],
        );

        final overflowMenu = hasOverflow
            ? SizedBox(
                width: buttonSize,
                height: buttonSize,
                child: Material(
                  color: colors.surfaceContainerHigh,
                  shape: const CircleBorder(),
                  clipBehavior: Clip.antiAlias,
                  child: PopupMenuButton<String>(
                    tooltip: strings.moreOptions,
                    padding: EdgeInsets.zero,
                    icon: Icon(
                      Icons.more_vert_rounded,
                      size: 20,
                      color: colors.onSurfaceVariant,
                    ),
                    enabled: active,
                    onSelected: (choice) {
                      switch (choice) {
                        case 'unread':
                          onFirstUnread?.call();
                        case 'jump':
                          if (visibleCount != 0) onJump?.call();
                      }
                    },
                    itemBuilder: (_) => [
                      if (onFirstUnread != null)
                        PopupMenuItem(
                          value: 'unread',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.mark_chat_unread_outlined,
                            ),
                            title: Text(unreadLabel),
                          ),
                        ),
                      if (onJump != null)
                        PopupMenuItem(
                          value: 'jump',
                          enabled: visibleCount != 0,
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.numbers_rounded),
                            title: Text(strings.bookFlowJump),
                          ),
                        ),
                    ],
                  ),
                ),
              )
            : null;

        final actionItems = <Widget>[
          if (onDownload != null)
            tool(
              downloadLabel,
              Icons.download_outlined,
              onDownload,
              squircle: true,
              size: buttonSize,
            ),
          if (onLocate != null)
            tool(
              strings.findCurrentChapter,
              Icons.my_location_rounded,
              onLocate,
              size: buttonSize,
            ),
          if (!compact && onFirstUnread != null)
            tool(
              unreadLabel,
              Icons.mark_chat_unread_outlined,
              onFirstUnread,
              size: buttonSize,
            ),
          if (!compact && onJump != null)
            tool(
              strings.bookFlowJump,
              Icons.numbers_rounded,
              visibleCount == 0 ? null : onJump,
              size: buttonSize,
            ),
          searchAndFilter,
          ?overflowMenu,
        ];

        final useSingleRow = bounds.maxWidth >= 300;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (useSingleRow)
              Row(
                children: [
                  Expanded(child: heading),
                  const SizedBox(width: Space.sm),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var i = 0; i < actionItems.length; i++) ...[
                        if (i > 0) SizedBox(width: gap),
                        actionItems[i],
                      ],
                    ],
                  ),
                ],
              )
            else
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: Space.sm,
                runSpacing: Space.xs,
                children: [
                  heading,
                  Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actionItems,
                  ),
                ],
              ),
            if (customOrder || search != null)
              Padding(
                padding: const EdgeInsets.only(top: Space.xs),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: ActionChip(
                    avatar: Icon(
                      view.descending
                          ? Icons.arrow_downward
                          : Icons.arrow_upward,
                      size: 18,
                      semanticLabel: view.descending
                          ? strings.descending
                          : strings.ascending,
                    ),
                    label: Text(
                      _orderLabel(strings, view.order),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    tooltip: view.descending
                        ? strings.ascending
                        : strings.descending,
                    onPressed: active
                        ? () => onView(
                            view.copyWith(descending: !view.descending),
                          )
                        : null,
                  ),
                ),
              ),
            if (search != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.sm),
                child: TextField(
                  controller: search,
                  focusNode: searchFocus,
                  textInputAction: TextInputAction.search,
                  autofocus: true,
                  enabled: active || editingDuringRefresh,
                  onChanged: onQuery,
                  onSubmitted: active ? onSubmit : null,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: colors.surfaceContainerHigh,
                    border: const OutlineInputBorder(
                      borderSide: BorderSide.none,
                      borderRadius: Space.control,
                    ),
                    prefixIcon: MediaQuery.textScalerOf(context).scale(16) > 20
                        ? null
                        : const Icon(Icons.search_rounded),
                    label: Text(strings.searchChapters, maxLines: 3),
                    hint: Text(
                      strings.bookFlowChapterSearchHint,
                      style: Theme.of(context).textTheme.bodyMedium,
                      softWrap: true,
                      maxLines: 8,
                    ),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: search!,
                      builder: (_, value, _) => IconButton(
                        tooltip: value.text.isEmpty
                            ? strings.close
                            : strings.clearSearch,
                        icon: const Icon(Icons.close),
                        onPressed:
                            !active &&
                                (!editingDuringRefresh || value.text.isEmpty)
                            ? null
                            : value.text.isEmpty
                            ? onSearch
                            : () {
                                search!.clear();
                                onQuery('');
                                searchFocus.requestFocus();
                              },
                      ),
                    ),
                  ),
                ),
              ),
            if (view.filters.isNotEmpty)
              Wrap(
                spacing: Space.sm,
                runSpacing: Space.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final filter in view.filters.entries)
                    InputChip(
                      key: ValueKey(filter.key),
                      avatar: Icon(
                        filter.value
                            ? Icons.check_rounded
                            : Icons.visibility_off_outlined,
                        size: 18,
                        semanticLabel: filter.value
                            ? strings.chapterFilterOnly
                            : strings.hide,
                      ),
                      label: Text(
                        filterLabel(strings, filter.key),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onDeleted: active
                          ? () => onView(view.without(filter.key))
                          : null,
                    ),
                  if (view.filters.length > 1)
                    TextButton(
                      onPressed: active
                          ? () => onView(view.copyWith(filters: const {}))
                          : null,
                      child: Text(strings.clearFilters),
                    ),
                ],
              ),
            const Divider(height: Space.md),
          ],
        );
      },
    );
  }
}
