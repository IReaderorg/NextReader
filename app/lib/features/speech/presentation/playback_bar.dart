import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../design/reading_bottom_bar.dart';

/// IReader's six transport buttons keep a stable location at chapter edges.
class PlaybackBar extends StatelessWidget {
  const PlaybackBar({
    super.key,
    required this.label,
    required this.playing,
    this.paused = false,
    required this.toggle,
    required this.previousChapter,
    required this.nextChapter,
    this.previousChapterTitle,
    this.nextChapterTitle,
    required this.previousParagraph,
    required this.nextParagraph,
    required this.settings,
  });
  final String label;
  final String? previousChapterTitle, nextChapterTitle;
  final bool playing;
  final bool paused;
  final VoidCallback? toggle,
      previousChapter,
      nextChapter,
      previousParagraph,
      nextParagraph,
      settings;

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    String destination(String action, String? title) =>
        title == null || title.trim().isEmpty
        ? action
        : strings.readerOptionValue(action, title);
    final style = IconButton.styleFrom(
      minimumSize: const Size.square(Space.target),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.standard,
    );
    Widget button(
      String label,
      IconData icon,
      double size,
      VoidCallback? onTap,
    ) => IconButton(
      tooltip: label,
      style: style,
      icon: Icon(icon, textDirection: TextDirection.ltr),
      iconSize: size,
      onPressed: onTap,
    );
    final back = button(
      destination(strings.previousChapter, previousChapterTitle),
      rtl ? Icons.fast_forward_rounded : Icons.fast_rewind_rounded,
      24,
      previousChapter,
    );
    final previous = button(
      strings.previousParagraph,
      rtl ? Icons.skip_next_rounded : Icons.skip_previous_rounded,
      28,
      previousParagraph,
    );
    final next = button(
      strings.nextParagraph,
      rtl ? Icons.skip_previous_rounded : Icons.skip_next_rounded,
      28,
      nextParagraph,
    );
    final colors = Theme.of(context).colorScheme;
    final playIcon = Icon(
      playing
          ? Icons.pause_rounded
          : paused
          ? Icons.play_circle_outline_rounded
          : Icons.play_arrow_rounded,
    );
    Widget transport(bool expanded) => Material(
      color: colors.surfaceContainerHigh,
      shape: StadiumBorder(
        side: BorderSide(color: readingOverlayBorderColor(context, alpha: .32)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.xs, vertical: 2),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: Space.xs,
          children: [
            previous,
            if (expanded)
              SizedBox(
                width: Space.target * 3,
                child: Tooltip(
                  message: label,
                  excludeFromSemantics: true,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.square(Space.target),
                      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                    ),
                    onPressed: toggle,
                    icon: playIcon,
                    label: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              )
            else
              IconButton.filled(
                tooltip: label,
                style: style,
                icon: playIcon,
                iconSize: 30,
                onPressed: toggle,
              ),
            next,
          ],
        ),
      ),
    );
    final forward = button(
      destination(strings.nextChapter, nextChapterTitle),
      rtl ? Icons.fast_rewind_rounded : Icons.fast_forward_rounded,
      24,
      nextChapter,
    );
    final configure = button(
      strings.ttsSettings,
      Icons.settings_outlined,
      24,
      settings,
    );
    Widget row(List<Widget> buttons) => SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceEvenly,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: buttons,
      ),
    );
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 360 || size.height < 460;
    final horizontal = compact ? Space.sm : Space.md;
    return ReadingBottomBar(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontal,
          compact ? Space.xs : Space.sm,
          horizontal,
          compact ? Space.sm : Space.md,
        ),
        child: ReadingControlTray(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.xs,
            vertical: Space.xs,
          ),
          child: LayoutBuilder(
            builder: (context, box) {
              final singleRow = box.maxWidth >= Space.target * 6;
              final showLabel =
                  box.maxWidth >= Space.target * (singleRow ? 8 : 5) &&
                  MediaQuery.textScalerOf(context).scale(14) <= 21;
              final controls = transport(showLabel);
              if (singleRow) return row([back, controls, forward, configure]);
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  controls,
                  const SizedBox(height: Space.xs),
                  row([back, configure, forward]),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
