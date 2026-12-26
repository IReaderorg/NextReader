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
  final VoidCallback? toggle,
      previousChapter,
      nextChapter,
      previousParagraph,
      nextParagraph;
  final VoidCallback settings;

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
    final transport = [
      button(
        strings.previousParagraph,
        rtl ? Icons.skip_next_rounded : Icons.skip_previous_rounded,
        28,
        previousParagraph,
      ),
      IconButton.filled(
        tooltip: label,
        style: style,
        icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
        iconSize: 32,
        onPressed: toggle,
      ),
      button(
        strings.nextParagraph,
        rtl ? Icons.skip_previous_rounded : Icons.skip_next_rounded,
        28,
        nextParagraph,
      ),
    ];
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
    final paragraphControls = Material(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      shape: const StadiumBorder(),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: transport,
      ),
    );
    return ReadingBottomBar(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs),
        child: LayoutBuilder(
          builder: (context, box) => box.maxWidth >= Space.target * 6
              ? row([back, paragraphControls, forward, configure])
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    paragraphControls,
                    row([back, configure, forward]),
                  ],
                ),
        ),
      ),
    );
  }
}
