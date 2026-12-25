import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/design/reading_bottom_bar.dart';
import 'package:nextreader/l10n/app_strings.dart';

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

class ReaderTopBar extends StatefulWidget {
  const ReaderTopBar({
    super.key,
    required this.title,
    required this.bookmarked,
    required this.onBookmark,
    required this.onReload,
    required this.onAction,
    required this.actions,
    this.counter,
    this.canTranslate = false,
    this.canGenerateArt = false,
    this.canReport = false,
  });

  final String title;
  final Widget? counter;
  final bool bookmarked, canTranslate, canGenerateArt, canReport;
  final VoidCallback? onBookmark, onReload;
  final ValueChanged<String>? onAction;
  final PopupMenuItemBuilder<String> actions;

  @override
  State<ReaderTopBar> createState() => _ReaderTopBarState();
}

class _ReaderTopBarState extends State<ReaderTopBar> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final show = _expanded && widget.onAction != null;
    final heading = Text(
      widget.title,
      maxLines: widget.counter == null ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
    );
    final height = (MediaQuery.textScalerOf(context).scale(16) * 3 + 8)
        .clamp(kToolbarHeight, 104.0)
        .toDouble();
    Widget shortcut(String key, String label, IconData icon) => IconButton(
      tooltip: label,
      icon: Icon(icon),
      onPressed: () => widget.onAction?.call(key),
    );
    return Material(
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(20)),
      ),
      clipBehavior: Clip.antiAlias,
      color: theme.colorScheme.surface,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: height,
              child: AppBar(
                primary: false,
                toolbarHeight: height,
                backgroundColor: Colors.transparent,
                scrolledUnderElevation: 0,
                leading: const BackButton(),
                titleSpacing: 0,
                title: widget.counter == null
                    ? heading
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [heading, widget.counter!],
                      ),
                actions: [
                  IconButton(
                    onPressed: widget.onBookmark,
                    tooltip: widget.bookmarked
                        ? s.readerRemoveBookmark
                        : s.readerBookmarkChapter,
                    icon: Icon(
                      widget.bookmarked
                          ? Icons.bookmark_rounded
                          : Icons.bookmark_border_rounded,
                    ),
                  ),
                  IconButton(
                    onPressed: widget.onReload,
                    tooltip: s.readerReloadChapter,
                    icon: const Icon(Icons.sync_rounded),
                  ),
                  Semantics(
                    expanded: show,
                    child: IconButton(
                      tooltip: s.readerActions,
                      onPressed: widget.onAction == null
                          ? null
                          : () => setState(() => _expanded = !show),
                      icon: Icon(
                        show
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (show)
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  children: [
                    shortcut(
                      'search',
                      s.readerSearchChapter,
                      Icons.search_rounded,
                    ),
                    if (widget.canTranslate)
                      shortcut(
                        'translate',
                        s.translate,
                        Icons.translate_rounded,
                      ),
                    if (widget.canGenerateArt)
                      shortcut('art', s.readerArtPrompt, Icons.brush_rounded),
                    if (widget.canReport)
                      shortcut(
                        'book_website',
                        s.bookWebsite,
                        Icons.public_rounded,
                      ),
                    if (widget.canReport)
                      shortcut(
                        'source_report',
                        s.sourceReportTitle,
                        Icons.report_rounded,
                      ),
                    PopupMenuButton<String>(
                      tooltip: s.moreOptions,
                      icon: const Icon(Icons.more_horiz_rounded),
                      onSelected: widget.onAction,
                      itemBuilder: widget.actions,
                    ),
                  ],
                ),
              ),
          ],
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
    this.jumpToChapter,
    this.titleAt,
    this.autoScroll,
    this.onListen,
    this.onSettings,
  });
  final int index, count;
  final String chapterTitle;
  final ValueChanged<int>? jumpToChapter;
  final String Function(int)? titleAt;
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
  bool _withinChapter = false;

  @override
  void didUpdateWidget(ReaderNavigationBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.index != widget.index || oldWidget.count != widget.count) {
      _drag.value = null;
    }
  }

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
    final canSwitch =
        widget.jumpToChapter != null && widget.count > 1 && widget.seek != null;
    final chapters = canSwitch && !_withinChapter;
    final last = widget.count - 1;
    int preview(double value) => (value * last).round().clamp(0, last).toInt();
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
              trackHeight: chapters ? 14 : 8,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
            ),
            child: ListenableBuilder(
              listenable: chapters
                  ? _drag
                  : Listenable.merge([widget.progress, _drag]),
              builder: (_, _) => Slider(
                key: Key(
                  chapters ? 'reader-chapter-slider' : 'reader-progress',
                ),
                value:
                    (_drag.value ??
                            (chapters
                                ? widget.index / last
                                : widget.progress.value))
                        .clamp(0.0, 1.0),
                semanticFormatterCallback: (candidate) => chapters
                    ? labels.chapterPosition(
                        preview(candidate) + 1,
                        widget.count,
                      )
                    : labels.readerProgressPercent((candidate * 100).round()),
                onChanged: widget.seek == null ? null : (n) => _drag.value = n,
                onChangeEnd: widget.seek == null
                    ? null
                    : (n) {
                        _drag.value = null;
                        if (!chapters) {
                          widget.seek?.call(n);
                          return;
                        }
                        final target = preview(n);
                        if (target != widget.index) {
                          widget.jumpToChapter?.call(target);
                        }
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

    return ReadingBottomBar(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ValueListenableBuilder<double?>(
              valueListenable: _drag,
              builder: (context, drag, _) {
                final target = drag != null && chapters
                    ? preview(drag)
                    : widget.index;
                final name =
                    widget.titleAt?.call(target) ?? widget.chapterTitle;
                return Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          name.isNotEmpty
                              ? name
                              : labels.bookOrdinal(
                                  labels.formatNumber(target + 1),
                                ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: Space.xs),
                      Tooltip(
                        message: chapters
                            ? labels.readerSeekText
                            : labels.readerSeekChapter,
                        child: TextButton.icon(
                          onPressed: canSwitch
                              ? () => setState(() {
                                  _drag.value = null;
                                  _withinChapter = !_withinChapter;
                                })
                              : null,
                          icon: canSwitch
                              ? Icon(
                                  chapters
                                      ? Icons.menu_book_rounded
                                      : Icons.subject_rounded,
                                  size: 16,
                                )
                              : null,
                          label: Text(
                            labels.chapterRatio(target + 1, widget.count),
                            semanticsLabel: labels.chapterPosition(
                              target + 1,
                              widget.count,
                            ),
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: colors.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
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
  }
}
