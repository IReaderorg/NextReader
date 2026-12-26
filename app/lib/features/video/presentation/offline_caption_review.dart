part of 'offline_media_page.dart';

const _maxSavedTracks = 4;
typedef _TrackEdit = ({int? index, bool remove});

String _trackLabel(AppStrings s, int index, String language) =>
    s.offlineTrackLabel(s.formatNumber(index + 1), language);

Future<_TrackEdit?> _reviewSavedTracks(
  BuildContext context, {
  required String media,
  required List<String> languages,
  required bool canSave,
  required ValueChanged<ModalRoute<dynamic>> onRoute,
}) => sheet<_TrackEdit>(
  context,
  Builder(
    builder: (context) {
      onRoute(ModalRoute.of(context)!);
      final s = context.l10n;
      final theme = Theme.of(context);
      return ListView(
        shrinkWrap: true,
        padding: Space.sheet,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    s.offlineTrackManage,
                    style: theme.textTheme.titleLarge,
                  ),
                ),
              ),
              const CloseButton(),
            ],
          ),
          MetadataLabel(media, maxLines: 5, style: theme.textTheme.bodyMedium),
          const SizedBox(height: Space.md),
          SettingsGroup(
            children: [
              for (final (index, language) in languages.indexed)
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    Space.md,
                    Space.sm,
                    Space.xs,
                    Space.sm,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            MetadataLabel(
                              language,
                              maxLines: 3,
                              style: theme.textTheme.titleMedium,
                            ),
                            Text(
                              index == 0
                                  ? s.offlineTrackPrimary(
                                      s.formatNumber(index + 1),
                                    )
                                  : s.offlineCaptionTrack(
                                      s.formatNumber(index + 1),
                                    ),
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      if (canSave)
                        IconButton(
                          tooltip: s.offlineTrackReplaceLabel(
                            _trackLabel(s, index, language),
                          ),
                          icon: const Icon(Icons.swap_horiz_rounded),
                          onPressed: () => Navigator.pop<_TrackEdit>(context, (
                            index: index,
                            remove: false,
                          )),
                        ),
                      IconButton(
                        tooltip: s.offlineTrackRemoveLabel(
                          _trackLabel(s, index, language),
                        ),
                        icon: const Icon(Icons.delete_outline_rounded),
                        onPressed: () => Navigator.pop<_TrackEdit>(context, (
                          index: index,
                          remove: true,
                        )),
                      ),
                    ],
                  ),
                ),
              if (canSave && languages.length < _maxSavedTracks)
                ActionTile(
                  icon: Icons.add_rounded,
                  title: s.offlineTrackAdd,
                  onTap: () => Navigator.pop<_TrackEdit>(context, (
                    index: null,
                    remove: false,
                  )),
                ),
            ],
          ),
          const SizedBox(height: Space.md),
          Text(
            s.offlineTrackHint(
              s.formatNumber(languages.length),
              s.formatNumber(_maxSavedTracks),
            ),
            style: theme.textTheme.bodySmall,
          ),
        ],
      );
    },
  ),
);

Future<MapEntry<int, String>?> _chooseProviderTrack(
  BuildContext context, {
  required List<MapEntry<int, String>> options,
  required bool replacing,
  required ValueChanged<ModalRoute<dynamic>> onRoute,
}) => sheet<MapEntry<int, String>>(
  context,
  Builder(
    builder: (context) {
      onRoute(ModalRoute.of(context)!);
      final s = context.l10n;
      return ListView.builder(
        padding: Space.sheet,
        shrinkWrap: true,
        itemCount: options.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Row(
              children: [
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      replacing
                          ? s.offlineCaptionReplace
                          : s.offlineCaptionDownload,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                ),
                const CloseButton(),
              ],
            );
          }
          final option = options[index - 1];
          return ListTile(
            leading: const Icon(Icons.subtitles_outlined),
            title: MetadataLabel(option.value, maxLines: 2),
            subtitle: Text(
              s.offlineCaptionTrack(s.formatNumber(option.key + 1)),
            ),
            onTap: () => Navigator.pop(context, option),
          );
        },
      );
    },
  ),
);
