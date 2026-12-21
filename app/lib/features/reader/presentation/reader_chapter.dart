import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import '../domain/reader_options.dart';
import 'paged_chapter.dart';
import 'reader_navigation.dart';
import 'reader_time.dart';

/// One chapter surface for page, scroll and infinite modes. Only the current
/// chapter owns the progress key. A page change rebuilds just the counter.
class ReaderChapter extends StatelessWidget {
  const ReaderChapter({
    super.key,
    required this.title,
    required this.index,
    required this.count,
    required this.active,
    required this.settings,
    required this.onAction,
    required this.child,
    this.pages,
    this.elapsed,
    this.estimatedMinutes,
    this.headerInViewport = false,
    this.pagedBarVisible = false,
  });

  final Duration Function()? elapsed;
  final int? estimatedMinutes;
  final String title;
  final int index, count;
  final bool active;
  // A hidden dock gives the viewport the active title and restore action.
  final bool headerInViewport;
  final bool pagedBarVisible;
  final ReadingPreferences settings;
  final ValueChanged<ReadingAction> onAction;
  final Widget child;
  final ValueListenable<PageProgress?>? pages;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paged = pages != null;
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (settings.showPageNumber ||
            settings.showCurrentTime ||
            elapsed != null) ...[
          DefaultTextStyle(
            style: theme.textTheme.labelLarge!.copyWith(
              color: theme.colorScheme.primary,
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: Space.sm,
              children: [
                if (settings.showPageNumber)
                  ReaderCounter(
                    index: index,
                    count: count,
                    active: active,
                    pages: pages,
                    reserveSpace: pagedBarVisible,
                  ),
                if (elapsed != null)
                  active
                      ? ReaderTime(
                          elapsed: elapsed,
                          estimatedMinutes: estimatedMinutes,
                        )
                      : const SizedBox.square(dimension: 24),
                if (settings.showCurrentTime) const ReaderTime(),
              ],
            ),
          ),
          const SizedBox(height: Space.sm),
        ],
        Semantics(
          container: !headerInViewport,
          header: headerInViewport ? null : true,
          excludeSemantics: headerInViewport,
          // The dock already shows the chapter title. Avoid painting
          // part of it underneath the bar, keeping the heading and height.
          child: Opacity(
            opacity: pagedBarVisible ? 0 : 1,
            alwaysIncludeSemantics: true,
            child: Text(
              title,
              style: paged
                  ? theme.textTheme.titleMedium
                  : theme.textTheme.headlineMedium,
              maxLines: paged ? 1 : null,
              overflow: paged ? TextOverflow.ellipsis : null,
            ),
          ),
        ),
        SizedBox(height: paged ? Space.sm : Space.section),
        if (paged) Expanded(child: child) else child,
      ],
    );
    return ReaderTouchSurface(
      options: settings.readerOptions,
      onAction: onAction,
      child: paged
          ? Padding(
              padding: EdgeInsets.symmetric(
                horizontal: settings.sideMargin,
                vertical: settings.verticalMargin,
              ),
              child: content,
            )
          : content,
    );
  }
}

/// Keep the inline counter's layout when the floating bar takes its place.
/// Removing that space would repaginate the chapter on every controls tap.
class ReaderCounter extends StatelessWidget {
  const ReaderCounter({
    super.key,
    required this.index,
    required this.count,
    required this.pages,
    this.active = true,
    this.reserveSpace = false,
  });

  final int index, count;
  final bool active, reserveSpace;
  final ValueListenable<PageProgress?>? pages;

  Widget _counter(BuildContext context, PageProgress? page) {
    final strings = context.l10n;
    final current = (page?.page ?? index) + 1;
    final total = page?.count ?? count;
    return Semantics(
      container: true,
      child: Text(
        strings.chapterRatio(current, total),
        key: active && !reserveSpace ? const Key('reader-position') : null,
        style: Theme.of(context).textTheme.labelLarge
            ?.copyWith(color: Theme.of(context).colorScheme.primary),
        semanticsLabel: page == null
            ? strings.chapterPosition(current, total)
            : strings.setupPosition(current, total),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final progress = pages;
    final value = progress == null
        ? _counter(context, null)
        : ValueListenableBuilder<PageProgress?>(
            valueListenable: progress,
            builder: (context, value, _) => _counter(context, value),
          );
    if (!reserveSpace) return value;
    return Visibility(
      visible: false,
      maintainState: true,
      maintainAnimation: true,
      maintainSize: true,
      child: value,
    );
  }
}

class ReaderChapterEnd extends StatelessWidget {
  const ReaderChapterEnd({
    super.key,
    required this.complete,
    required this.onPressed,
    this.interrupted = false,
  });
  final bool complete, interrupted;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    return Padding(
      padding: const EdgeInsets.only(top: Space.section, bottom: 64),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (interrupted) ...[
            Text(strings.endOfAllLoadedChapters, textAlign: TextAlign.center),
            const SizedBox(height: Space.md),
          ],
          FilledButton.tonal(
            onPressed: onPressed,
            child: Text(complete ? strings.bookFinish : strings.nextChapter),
          ),
        ],
      ),
    );
  }
}
