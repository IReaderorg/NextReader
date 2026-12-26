part of 'subtitle_controls.dart';

enum _PersonalAction { status, restore, save, delete }

extension _PersonalSelection on SubtitleControls {
  bool get _personalBusy => _working || _applyingTranslation;

  bool _canSave(String? revision) =>
      !_personalBusy &&
      _session == null &&
      visible &&
      (_picked || _restored != null && _restored == revision);

  Future<PersonalCaptions?> _personalCopy(
    bool Function() approved,
    bool includeTranslation,
  ) async {
    if (!approved()) return null;
    final lines = <String>[];
    if (includeTranslation) {
      if (!_hasTranslation) return null;
      // The translator starts near the playing scene. Reassemble its accepted
      // batches in cue order, never in the map's insertion order.
      const step = SubtitleControls._batchSize;
      for (var start = 0; start < _cues.length; start += step) {
        if (!approved()) return null;
        final batch = _translated[start ~/ step];
        final expected = (_cues.length - start).clamp(1, step);
        if (batch == null || batch.length != expected) {
          throw StateError('video.incompleteTranslation');
        }
        lines.addAll(batch);
        if (lines.length % 96 == 0) await Future<void>.delayed(Duration.zero);
      }
      if (!approved()) return null;
      if (lines.length != _cues.length) {
        throw StateError('video.incompleteTranslation');
      }
    }
    return (
      cues: _cues,
      delayMs: _delay,
      translated: lines,
      target: includeTranslation ? _target : null,
    );
  }
}

class _PersonalSection extends StatelessWidget {
  const _PersonalSection({
    required this.controls,
    required this.revision,
    required this.pending,
    required this.known,
    required this.issue,
    required this.onAction,
  });

  final SubtitleControls controls;
  final String? revision;
  final _PersonalAction? pending;
  final bool known;
  final FileIssue? issue;
  final ValueChanged<_PersonalAction> onAction;

  bool get ownsTrack =>
      known && revision != null && controls._restored == revision;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final busy = pending != null || controls._personalBusy;
    final saved = known && revision != null;
    final restore =
        saved && (!ownsTrack || controls._problem == _Problem.personal);
    final save = known && controls._canSave(revision);
    final retry = !known && issue != null && issue != FileIssue.unsupported;
    final message = switch (issue) {
      FileIssue.unsupported => s.personalCaptionsUnsupported,
      FileIssue.changed => s.personalCaptionsChanged,
      FileIssue.limit => s.personalCaptionsLimit,
      FileIssue.busy => s.offlineMediaBusy,
      FileIssue.unavailable => s.personalCaptionsUnavailable,
      null => known && !saved && !save ? s.personalCaptionsHint : null,
      _ => known ? s.personalCaptionsFailed : s.personalCaptionsUnavailable,
    };
    return SettingsGroup(
      children: [
        ListTile(
          leading: Icon(
            ownsTrack && controls.visible
                ? Icons.check_rounded
                : Icons.subtitles_outlined,
          ),
          title: Text(s.personalCaptionsTitle),
          selected: ownsTrack && controls.visible,
          onTap: !ownsTrack || controls.visible || busy
              ? null
              : () {
                  if (ownsTrack && ModalRoute.isCurrentOf(context) == true) {
                    controls._setDisplay(true);
                  }
                },
          subtitle: message == null
              ? null
              : Semantics(
                  liveRegion: issue != null,
                  child: Text(
                    message,
                    style: issue == null
                        ? null
                        : TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                ),
          trailing: saved
              ? IconButton(
                  tooltip: s.personalCaptionsDelete,
                  icon: const Icon(Icons.delete_outline_rounded),
                  onPressed: busy
                      ? null
                      : () => onAction(_PersonalAction.delete),
                )
              : null,
        ),
        if (pending == _PersonalAction.status) const LinearProgressIndicator(),
        if (restore || save || retry)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              Space.md,
              0,
              Space.md,
              Space.sm,
            ),
            child: Wrap(
              spacing: Space.sm,
              children: [
                if (retry)
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () => onAction(_PersonalAction.status),
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(s.retry),
                  ),
                if (restore)
                  FilledButton.tonalIcon(
                    onPressed: busy
                        ? null
                        : () => onAction(_PersonalAction.restore),
                    icon: const Icon(Icons.closed_caption_outlined),
                    label: Text(s.personalCaptionsRestore),
                  ),
                if (save)
                  TextButton.icon(
                    onPressed: busy
                        ? null
                        : () => onAction(_PersonalAction.save),
                    icon: const Icon(Icons.save_outlined),
                    label: Text(
                      saved
                          ? s.personalCaptionsReplace
                          : s.personalCaptionsSave,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

// null cancels; false explicitly saves just the file and timing. Translation
// consent starts unchecked for each save, including replacements.
Future<bool?> _confirmPersonal(
  BuildContext context, {
  required bool removing,
  required bool replacing,
  required String? target,
  required bool partial,
  required ValueChanged<ModalRoute<dynamic>> onRoute,
}) async {
  final s = context.l10n;
  final title = removing
      ? s.personalCaptionsDelete
      : replacing
      ? s.personalCaptionsReplace
      : s.personalCaptionsSave;
  final detail = removing
      ? s.personalCaptionsDeleteConsent
      : replacing
      ? s.personalCaptionsReplaceConsent
      : s.personalCaptionsConsent;
  if (target == null && !partial) {
    final accepted = await confirmReaderAction(
      context,
      title,
      detail,
      action: title,
      onRoute: onRoute,
    );
    return accepted ? false : null;
  }
  var include = false;
  return showDialog<bool>(
    context: context,
    builder: (context) {
      onRoute(ModalRoute.of(context)!);
      return AlertDialog(
        insetPadding: MediaQuery.sizeOf(context).width < 360
            ? const EdgeInsets.all(Space.lg)
            : null,
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(detail),
            if (partial) ...[
              const SizedBox(height: Space.md),
              Text(s.personalCaptionsOriginalOnly),
            ] else if (target != null)
              StatefulBuilder(
                builder: (context, update) => CheckboxListTile(
                  title: Text(s.personalCaptionsInclude(target)),
                  contentPadding: EdgeInsets.zero,
                  value: include,
                  onChanged: (value) => update(() => include = value == true),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, include),
            child: Text(title),
          ),
        ],
      );
    },
  );
}
