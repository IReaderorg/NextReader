import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/subtitles.dart';
import 'subtitle_controls.dart';

String playbackTime(AppStrings s, int millis) {
  final seconds = Duration(milliseconds: millis).inSeconds;
  String two(int value) => s.formatNumber(value).padLeft(2, s.formatNumber(0));
  return [
    if (seconds >= 3600) s.formatNumber(seconds ~/ 3600),
    two(seconds ~/ 60 % 60),
    two(seconds % 60),
  ].join(':');
}

class VideoTimelineSheet extends StatelessWidget {
  const VideoTimelineSheet({
    super.key,
    required this.captions,
    required this.timeline,
    required this.seekable,
  });

  final SubtitleControls captions;
  final PlaybackTimeline timeline;
  final bool seekable;

  String _name(AppStrings s, String kind) => switch (kind) {
    'intro' => s.videoIntro,
    'outro' => s.videoOutro,
    'recap' => s.videoRecap,
    'preview' => s.videoPreview,
    'ad' => s.videoAd,
    'highlight' => s.videoHighlight,
    _ => s.videoChapter,
  };

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final current = captions.cues.isNotEmpty;
    final rows = current ? captions.cues : timeline.transcript;
    return Column(
      children: [
        Padding(
          padding: Space.gutter,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  rows.isNotEmpty ? s.videoTranscript : s.videoChapters,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: s.close,
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: Space.sheet,
            itemCount: rows.length + 1,
            itemBuilder: (context, index) {
              if (index == 0) {
                if (timeline.markers.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(bottom: Space.lg),
                  child: SettingsGroup(
                    children: [
                      for (final marker in timeline.markers)
                        ListTile(
                          leading: const Icon(Icons.flag_outlined),
                          title: Text(_name(s, marker.kind)),
                          subtitle: Text(playbackTime(s, marker.startMs)),
                          onTap: seekable
                              ? () => Navigator.pop(context, marker.startMs)
                              : null,
                          trailing: seekable && marker.endMs > marker.startMs
                              ? IconButton(
                                  onPressed: () => Navigator.pop(context, marker.endMs),
                                  tooltip: s.videoSkipSection,
                                  icon: const Icon(Icons.skip_next_rounded),
                                )
                              : null,
                        ),
                    ],
                  ),
                );
              }
              final row = rows[index - 1];
              final time = row.startMs + (current ? captions.delay : 0);
              return ValueListenableBuilder<int>(
                valueListenable: captions.focused,
                builder: (context, selected, _) => ListTile(
                  selected: current && selected == index - 1,
                  selectedTileColor: theme.colorScheme.secondaryContainer,
                  selectedColor: theme.colorScheme.onSecondaryContainer,
                  shape: const RoundedRectangleBorder(borderRadius: Space.control),
                  leading: Text(
                    playbackTime(s, time < 0 ? 0 : time),
                    style: theme.textTheme.labelLarge,
                    textDirection: TextDirection.ltr,
                  ),
                  title: Text(row.text),
                  onTap: seekable ? () => Navigator.pop(context, time) : null,
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
