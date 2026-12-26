part of 'offline_media_page.dart';

// Display values only. Two matching titles never establish playback identity.
enum _ShelfField {
  title, season, language, edition;

  Object? value(OfflineEdition? details) {
    if (this == season) return details?.episode.season;
    final text = (switch (this) {
      _ShelfField.title => details?.episode.workTitle,
      _ShelfField.language => details?.language,
      _ShelfField.edition => details?.edition,
      _ShelfField.season => null,
    })?.trim();
    return text == null || text.isEmpty ? null : text;
  }

  String label(AppStrings s) => switch (this) {
    _ShelfField.title => s.title,
    _ShelfField.season => s.listeningShelfSeason,
    _ShelfField.language => s.language,
    _ShelfField.edition => s.listeningShelfEdition,
  };

  String display(AppStrings s, Object entry) => entry is int
      ? s.videoSeason(s.formatNumber(entry)) : entry as String;
}

Map<_ShelfField, List<Object>> _shelfOptions(
  List<MediaFile> items,
  Map<String, OfflineEdition> details,
) {
  if (items.length < 2 || details.isEmpty) return const {};
  final options = <_ShelfField, List<Object>>{};
  for (final field in _ShelfField.values) {
    final values = {for (final item in items) field.value(details[item.id])};
    if (values.length < 2) continue;
    final choices = values.whereType<Object>().toList()
      ..sort((a, b) => a is int && b is int
          ? a.compareTo(b)
          : (a as String).compareTo(b as String));
    options[field] = choices;
  }
  return options;
}

// On transfer polls only the received count of a running download may
// change in place. Ready files omit their history on these polls.
bool _sameShelfRows(List<MediaFile>? old, List<MediaFile> next) {
  if (old == null || old.length != next.length) return false;
  for (var i = 0; i < next.length; i++) {
    final a = old[i], b = next[i];
    if (a == b) continue;
    if (a.id != b.id || a.state != b.state || a.issue != b.issue ||
        a.audioOnly != b.audioOnly || a.hasTimeline != b.hasTimeline ||
        a.title != b.title || a.quality != b.quality || a.format != b.format ||
        a.subtitle != b.subtitle || a.total != b.total ||
        (a.state != FileState.downloading && a.received != b.received)) return false;
    if (b.state == FileState.ready && b.resumeMs == 0 && b.durationMs == 0) continue;
    if (a.resumeMs != b.resumeMs || a.durationMs != b.durationMs) return false;
  }
  return true;
}

class _ShelfFieldPicker extends StatelessWidget {
  const _ShelfFieldPicker(this.field, this.options, this.selected, this.onRoute);
  final _ShelfField field;
  final List<Object> options;
  final Object? selected;
  final ValueChanged<ModalRoute<dynamic>?> onRoute;

  @override
  Widget build(BuildContext context) {
    onRoute(ModalRoute.of(context));
    final s = context.l10n;
    return ListView.builder(
      padding: Space.sheet,
      shrinkWrap: true,
      itemCount: options.length + 2,
      itemBuilder: (context, index) {
        if (index == 0) {
          return ListTile(
            title: Text(field.label(s), style: Theme.of(context).textTheme.titleLarge),
            trailing: const CloseButton(),
          );
        }
        final value = index == 1 ? null : options[index - 2];
        final active = selected == value;
        return ListTile(
          title: Text(value == null ? s.all : field.display(s, value)),
          selected: active,
          trailing: active ? const Icon(Icons.check_rounded) : null,
          onTap: () => Navigator.pop(context, index - 2),
        );
      },
    );
  }
}
