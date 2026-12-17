import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../library/presentation/chapter_actions/chapter_bar.dart';
import '../../library/presentation/chapter_actions/chapter_list.dart';
import '../domain/listening_book.dart';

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
    return Material(
      color: colors.surfaceContainerHighest,
      elevation: 3,
      child: SafeArea(
        top: false,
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
      ),
    );
  }
}

class ListeningChapters extends StatefulWidget {
  const ListeningChapters({
    super.key,
    required this.book,
    required this.offset,
    required this.select,
  });
  final ListeningBook book;
  final int offset;
  final ValueChanged<int>? select;

  @override
  State<ListeningChapters> createState() => _ListeningChaptersState();
}

class _ListeningChaptersState extends State<ListeningChapters> {
  final _scroll = ScrollController(keepScrollOffset: false);
  bool _reverse = false;
  int _revision = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final source = widget.book;
    final count = source.chapters.length;
    final index = source.index + widget.offset;
    int mapped(int index) => _reverse ? count - 1 - index : index;
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: Space.lg),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      strings.content,
                      style: Theme.of(context).textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.my_location_rounded),
                    tooltip: strings.findCurrentChapter,
                    onPressed: () => setState(() => _revision++),
                  ),
                  IconButton(
                    icon: const Icon(Icons.swap_vert_rounded),
                    tooltip: strings.reverse,
                    onPressed: () => setState(() => _reverse = !_reverse),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            Expanded(
              child: ChapterList(
                key: ValueKey((_revision, _reverse, index)),
                controller: _scroll,
                header: const SizedBox.shrink(),
                count: count,
                anchor: mapped(index),
                row: (context, position) {
                  final target = mapped(position);
                  final offset = target - source.index;
                  return ChapterRow(
                    index: target,
                    info: source.chapters[target],
                    current: index == target,
                    mapped: false,
                    selected: false,
                    selecting: false,
                    numbersOnly: false,
                    open: widget.select != null && source.available(offset)
                        ? () {
                            Navigator.pop(context);
                            if (index != target) widget.select!(offset);
                          }
                        : null,
                    select: null,
                    transfer: null,
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
