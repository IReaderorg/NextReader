import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/floating_surface.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../library/domain/library.dart';

import 'package:nextreader/design/chapter_list.dart';

import '../domain/reader_options.dart';
import 'auto_scroll.dart';

/// Observe brief taps without taking the long-press or pan recognizer away
/// from selectable text. A second pointer, movement or long hold cancels it.
class ReaderTouchSurface extends StatefulWidget {
  const ReaderTouchSurface({
    super.key,
    required this.options,
    required this.onAction,
    required this.child,
  });

  /// Button taps finish before the surrounding page sees pointer-up.
  /// Do not also turn a page or hide the reader's controls.
  static Widget action({required Widget child}) => Builder(
    builder: (context) => Listener(
      onPointerUp: (_) =>
          context.findAncestorStateOfType<_ReaderTouchSurfaceState>()?._clear(),
      child: child,
    ),
  );

  final ReaderOptions options;
  final ValueChanged<ReadingAction> onAction;
  final Widget child;

  @override
  State<ReaderTouchSurface> createState() => _ReaderTouchSurfaceState();
}

class _ReaderTouchSurfaceState extends State<ReaderTouchSurface> {
  PointerDownEvent? _start;
  Timer? _timeout;

  void _clear() {
    _start = null;
    _timeout?.cancel();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) {
      if (_start != null || event.buttons != 1) {
        _clear();
        return;
      }
      _start = event;
      _timeout = Timer(const Duration(milliseconds: 330), _clear);
    },
    onPointerMove: (event) {
      final down = _start;
      if (down != null && (down.position - event.position).distance > 12) {
        _clear();
      }
    },
    onPointerCancel: (_) => _clear(),
    onPointerUp: (event) {
      final down = _start;
      _clear();
      if (down == null || down.pointer != event.pointer) return;
      final width = context.size?.width ?? 0;
      if (width > 0) {
        widget.onAction(widget.options.tap(event.localPosition.dx / width));
      }
    },
    child: widget.child,
  );
}

class ReaderTopBar extends StatelessWidget {
  const ReaderTopBar({
    super.key,
    required this.title,
    required this.bookmarked,
    required this.onBookmark,
    required this.onReload,
    required this.onAction,
    required this.actions,
    this.counter,
  });

  final String title;
  final Widget? counter;
  final bool bookmarked;
  final VoidCallback? onBookmark, onReload;
  final ValueChanged<String>? onAction;
  final PopupMenuItemBuilder<String> actions;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final heading = Text(
      title,
      maxLines: counter == null ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    );
    final pill = FloatingSurface(
      overText: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            IconButton(
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => Navigator.maybePop(context),
            ),
            Expanded(
              child: counter == null
                  ? heading
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [heading, counter!],
                    ),
            ),
            IconButton(
              onPressed: onBookmark,
              tooltip: bookmarked
                  ? s.readerRemoveBookmark
                  : s.readerBookmarkChapter,
              icon: Icon(
                bookmarked
                    ? Icons.bookmark_rounded
                    : Icons.bookmark_border_rounded,
              ),
            ),
            IconButton(
              onPressed: onReload,
              tooltip: s.readerReloadChapter,
              icon: const Icon(Icons.sync_rounded),
            ),
            PopupMenuButton<String>(
              tooltip: s.readerActions,
              enabled: onAction != null,
              icon: const Icon(Icons.more_horiz_rounded),
              onSelected: onAction,
              itemBuilder: actions,
            ),
          ],
        ),
      ),
    );
    return SafeArea(
      bottom: false,
      minimum: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: pill,
        ),
      ),
    );
  }
}

class ReaderNavigationBar extends StatefulWidget {
  const ReaderNavigationBar({
    super.key,
    required this.index,
    required this.count,
    required this.progress,
    required this.seek,
    required this.previous,
    required this.next,
    required this.chapters,
    this.chapterTitle = '',
    this.autoScroll,
    this.onListen,
    this.onSettings,
  });
  final int index, count;
  final String chapterTitle;
  final ValueListenable<double> progress;
  final ValueChanged<double>? seek;
  final VoidCallback? previous, next, onListen, onSettings;
  final VoidCallback chapters;
  final ReaderAutoScroll? autoScroll;

  @override
  State<ReaderNavigationBar> createState() => _ReaderNavigationBarState();
}

class _ReaderNavigationBarState extends State<ReaderNavigationBar> {
  final _drag = ValueNotifier<double?>(null);

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final autoScroll = widget.autoScroll;
    final labels = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    late final current = labels.formatNumber(widget.index + 1);
    late final progressSlider = Row(
      children: [
        IconButton(
          onPressed: widget.previous,
          icon: const Icon(Icons.arrow_back_rounded, size: 20),
          tooltip: labels.previousChapter,
          visualDensity: VisualDensity.compact,
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 8,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            ),
            child: ListenableBuilder(
              listenable: Listenable.merge([widget.progress, _drag]),
              builder: (_, _) => Slider(
                key: const Key('reader-progress'),
                value: (_drag.value ?? widget.progress.value).clamp(0.0, 1.0),
                semanticFormatterCallback: (candidate) =>
                    labels.readerProgressPercent((candidate * 100).round()),
                onChanged: widget.seek == null ? null : (n) => _drag.value = n,
                onChangeEnd: widget.seek == null
                    ? null
                    : (n) {
                        _drag.value = null;
                        widget.seek?.call(n);
                      },
              ),
            ),
          ),
        ),
        IconButton(
          onPressed: widget.next,
          icon: const Icon(Icons.arrow_forward_rounded, size: 20),
          tooltip: labels.nextChapter,
          visualDensity: VisualDensity.compact,
        ),
      ],
    );

    Widget bottomAction({
      Key? key,
      required IconData icon,
      required String label,
      required String tooltip,
      BoxConstraints? autoWidth,
      required VoidCallback? onTap,
      bool? active,
    }) {
      final fg = active == true
          ? colors.primary
          : onTap == null
          ? colors.onSurface.withValues(alpha: .38)
          : colors.onSurface;
      final style = theme.textTheme.labelSmall?.copyWith(
        color: fg,
        fontWeight: active == true ? FontWeight.w600 : FontWeight.w500,
      );
      var caption = label;
      if (autoWidth != null) {
        final width = TextPainter.computeWidth(
          text: TextSpan(text: label, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          locale: Localizations.maybeLocaleOf(context),
          maxLines: 1,
        );
        if (width > autoWidth.minWidth) caption = labels.auto;
      }
      final action = Semantics(
        container: true,
        button: true,
        enabled: onTap != null,
        toggled: active,
        child: Tooltip(
          message: tooltip,
          excludeFromSemantics: true,
          child: InkWell(
            key: key,
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: 6,
                horizontal: autoWidth == null ? 4 : 0,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 22, color: fg),
                  const SizedBox(height: 2),
                  Text(
                    caption,
                    semanticsLabel: tooltip,
                    textAlign: TextAlign.center,
                    maxLines: autoWidth == null ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      return autoWidth == null
          ? Expanded(child: action)
          : ConstrainedBox(constraints: autoWidth, child: action);
    }

    Widget actions(BuildContext context, BoxConstraints box) {
      final others =
          1 +
          (widget.onListen == null ? 0 : 1) +
          (widget.onSettings == null ? 0 : 1);
      final slot = box.maxWidth / (others + 1);
      // A long compact caption can take its natural width while every
      // adjacent action keeps a full touch target.
      final width = BoxConstraints(
        minWidth: slot,
        maxWidth: (box.maxWidth - others * kMinInteractiveDimension).clamp(
          slot,
          box.maxWidth,
        ),
      );
      return Row(
        children: [
          bottomAction(
            key: const Key('reader-chapters'),
            icon: Icons.menu_rounded,
            label: labels.chapters,
            tooltip: labels.chapters,
            onTap: widget.chapters,
          ),
          if (widget.onListen != null)
            bottomAction(
              icon: Icons.headphones_rounded,
              label: labels.play,
              tooltip: labels.bookListen,
              onTap: widget.onListen,
            ),
          if (autoScroll != null)
            ListenableBuilder(
              listenable: autoScroll,
              builder: (context, _) => bottomAction(
                icon: Icons.speed_rounded,
                label: labels.autoScroll,
                autoWidth: width,
                tooltip: labels.autoScroll,
                active: autoScroll.running,
                onTap: autoScroll.available
                    ? () {
                        if (autoScroll.running) {
                          autoScroll.stop();
                        } else {
                          unawaited(
                            autoScroll.start(
                              MediaQuery.devicePixelRatioOf(context),
                            ),
                          );
                        }
                      }
                    : null,
              ),
            ),
          if (widget.onSettings != null)
            bottomAction(
              icon: Icons.tune_rounded,
              label: labels.settings,
              tooltip: labels.bookPreferences,
              onTap: widget.onSettings,
            ),
        ],
      );
    }

    final card = FloatingSurface(
      overText: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.chapterTitle.isNotEmpty
                          ? widget.chapterTitle
                          : labels.bookOrdinal(current),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: Space.sm),
                  Semantics(
                    container: true,
                    child: Text(
                      labels.chapterRatio(widget.index + 1, widget.count),
                      semanticsLabel: labels.chapterPosition(
                        widget.index + 1,
                        widget.count,
                      ),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.seek != null)
              if (autoScroll == null)
                progressSlider
              else
                ListenableBuilder(
                  listenable: autoScroll,
                  child: progressSlider,
                  builder: (_, child) => autoScroll.running
                      ? AutomaticScrollBar(
                          controller: autoScroll,
                          progress: child!,
                        )
                      : child!,
                ),
            const SizedBox(height: 2),
            LayoutBuilder(builder: actions),
          ],
        ),
      ),
    );

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: card,
        ),
      ),
    );
  }
}

Future<int?> chooseReaderChapter(
  BuildContext context,
  List<ChapterInfo> chapters,
  List<bool> marks,
  int index,
) => sheet<int>(context, _ChapterPicker(chapters, marks, index));

class _ChapterPicker extends StatefulWidget {
  const _ChapterPicker(this.chapters, this.marks, this.index);
  final List<ChapterInfo> chapters;
  final List<bool> marks;
  final int index;
  @override
  State<_ChapterPicker> createState() => _ChapterPickerState();
}

class _ChapterPickerState extends State<_ChapterPicker> {
  final _scroll = ScrollController();
  final _search = TextEditingController();
  String _term = '';
  bool _reversed = false;
  bool _showCurrent = true;

  void _locate(List<int> visible) {
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() {
      if (!visible.contains(widget.index)) {
        _search.clear();
        _term = '';
      }
      _showCurrent = true;
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final visible = [
      for (final (i, row) in widget.chapters.indexed)
        if (_term.isEmpty || row.title.toLowerCase().contains(_term)) i,
    ];
    if (_reversed) {
      visible.setAll(0, visible.reversed.toList());
    }
    final anchorPos = _showCurrent ? visible.indexOf(widget.index) : -1;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  strings.content,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: strings.bookJump,
                icon: const Icon(Icons.location_on_rounded),
                onPressed: () => _locate(visible),
              ),
              IconButton(
                tooltip: strings.reverseChapterOrder,
                icon: Icon(
                  Icons.sort_rounded,
                  color: _reversed ? colors.primary : null,
                ),
                onPressed: () => setState(() => _reversed = !_reversed),
              ),
            ],
          ),
        ),
        Padding(
          padding: Space.gutter,
          child: TextField(
            controller: _search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              labelText: strings.searchChapters,
              isDense: true,
            ),
            onChanged: (value) {
              if (_scroll.hasClients) _scroll.jumpTo(0);
              setState(() {
                _term = value.trim().toLowerCase();
                _showCurrent = _term.isEmpty;
              });
            },
          ),
        ),
        const SizedBox(height: Space.sm),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 460),
            child: visible.isEmpty
                ? Center(child: Text(strings.noMatchesFound))
                : ChapterList(
                    header: const SizedBox.shrink(),
                    count: visible.length,
                    controller: _scroll,
                    anchor: anchorPos > 0 ? anchorPos : null,
                    row: (context, position) {
                      final i = visible[position];
                      final row = widget.chapters[i];
                      final active = i == widget.index;
                      return Padding(
                        key: ValueKey(i),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 2,
                        ),
                        child: ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          tileColor: active
                              ? colors.primaryContainer.withValues(alpha: .42)
                              : null,
                          leading: active
                              ? Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: colors.primary,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  alignment: Alignment.center,
                                  child: Icon(
                                    Icons.menu_book_rounded,
                                    size: 20,
                                    color: colors.onPrimary,
                                  ),
                                )
                              : Text(
                                  strings.formatNumber(i + 1),
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                          title: Text(
                            row.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: active
                                ? theme.textTheme.bodyLarge?.copyWith(
                                    color: colors.primary,
                                    fontWeight: FontWeight.w600,
                                  )
                                : null,
                          ),
                          subtitle: row.available || row.wasRead
                              ? Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      if (row.available)
                                        Icon(
                                          Icons.check_circle_rounded,
                                          size: 14,
                                          color: colors.primary,
                                          semanticLabel: strings.offline,
                                        ),
                                      if (row.wasRead) ...[
                                        if (row.available)
                                          const SizedBox(width: 6),
                                        Text(
                                          strings.read,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: colors.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ],
                                  ),
                                )
                              : null,
                          selected: active,
                          trailing: widget.marks[i]
                              ? Icon(
                                  Icons.bookmark_rounded,
                                  color: colors.primary,
                                  semanticLabel: strings.bookmarked,
                                )
                              : null,
                          onTap: () => Navigator.pop(context, i),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}
