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
    required this.previousParagraph,
    required this.nextParagraph,
    required this.settings,
  });
  final String label;
  final bool playing;
  final VoidCallback? toggle,
      previousChapter,
      nextChapter,
      previousParagraph,
      nextParagraph;
  final VoidCallback settings;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final strings = context.l10n;
    Widget button(
      String label,
      IconData icon,
      double size,
      VoidCallback? onTap, {
      Color? color,
    }) => IconButton(
      tooltip: label,
      style: IconButton.styleFrom(minimumSize: const Size.square(Space.target)),
      icon: Icon(icon),
      iconSize: size,
      color: color,
      onPressed: onTap,
    );
    return ReadingBottomBar(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Space.sm,
          vertical: Space.xs,
        ),
        child: SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceEvenly,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              button(
                strings.previousChapter,
                Icons.fast_rewind_rounded,
                24,
                previousChapter,
              ),
              button(
                strings.previousParagraph,
                Icons.skip_previous_rounded,
                28,
                previousParagraph,
              ),
              button(
                label,
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                32,
                toggle,
                color: colors.primary,
              ),
              button(
                strings.nextParagraph,
                Icons.skip_next_rounded,
                28,
                nextParagraph,
              ),
              button(
                strings.nextChapter,
                Icons.fast_forward_rounded,
                24,
                nextChapter,
              ),
              button(
                strings.ttsSettings,
                Icons.settings_outlined,
                24,
                settings,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
