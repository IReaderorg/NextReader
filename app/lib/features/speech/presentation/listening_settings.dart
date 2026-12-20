import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import 'audio_studio_page.dart';
import 'listening_appearance.dart';
import '../domain/listening_preferences.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import 'server_picker.dart';
import 'speech_messages.dart';
import 'sleep_timer.dart';
import '../domain/voices.dart';
import 'voice_picker.dart';

class ListeningSettings extends StatelessWidget {
  const ListeningSettings({
    super.key,
    required this.state,
    required this.repository,
    required this.run,
    required this.voiceManager,
    this.server,
    this.setServer,
    required this.preferences,
    required this.settings,
    required this.paper,
    required this.immersive,
    required this.readTranslated,
    required this.translated,
    required this.manageRules,
    required this.awaiting,
    required this.continuous,
    required this.setContinuous,
    required this.nextStatus,
    required this.paged,
    required this.setPaged,
    required this.clearResume,
    this.recoverPosition,
    this.onSleepTimer,
  });
  final SpeechState state;
  final SpeechRepository repository;
  final Future<void> Function(Future<void> Function()) run;
  final VoiceRepository? voiceManager;
  final SpeechServer? server;
  final ValueChanged<SpeechServer?>? setServer;
  final ListeningPreferences? preferences;
  final ReadingPreferences settings, paper;
  final ValueChanged<bool> immersive;
  final ValueChanged<bool>? readTranslated;
  final bool translated;
  final VoidCallback? manageRules;
  final bool awaiting, continuous, paged;
  final ValueChanged<bool>? setContinuous;
  final String? nextStatus;
  final ValueChanged<bool> setPaged;
  final VoidCallback clearResume;
  final VoidCallback? recoverPosition;
  final ValueChanged<int>? onSleepTimer;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final prefs = preferences;
    final editable =
        state.phase == SpeechPhase.idle || state.phase == SpeechPhase.failed;
    final selection = server == null
        ? (state.engine.isEmpty ? labels.systemDefault : state.engine)
        : labels.readerOptionValue(
            server!.kind.label(labels),
            '\u2066${Uri.parse(server!.address).origin}\u2069',
          );
    final selectedVoice = state.voices[state.voice] ?? state.voice;

    Widget sectionHeading(String title) => Padding(
      padding: const EdgeInsets.only(top: Space.md, bottom: Space.xs),
      child: Text(
        title,
        style: theme.textTheme.labelLarge?.copyWith(
          color: colors.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );

    final sleepCallback =
        onSleepTimer ??
        (awaiting
            ? null
            : (int minutes) =>
                  run(() => repository.configure(minutes: minutes)));

    return Drawer(
      width: MediaQuery.sizeOf(context).width.clamp(0, 460).toDouble(),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                Space.page,
                Space.sm,
                Space.xs,
                Space.sm,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      labels.ttsSettings,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: SingleChildScrollView(
                padding: Space.sheet,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (voiceManager case final manager?) ...[
                      sectionHeading(labels.ttsEngine),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: Space.xs),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    labels.currentEngine,
                                    style: theme.textTheme.bodyLarge?.copyWith(
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    selection,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: colors.primary,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  if (!editable) ...[
                                    const SizedBox(height: 2),
                                    Text(
                                      labels.speechStopToChange,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (setServer case final select?) ...[
                              const SizedBox(width: Space.sm),
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(
                                  shape: const StadiumBorder(),
                                  visualDensity: VisualDensity.compact,
                                ),
                                onPressed: !editable || awaiting
                                    ? null
                                    : () => showServerPicker(
                                        context,
                                        current: server,
                                        onChanged: select,
                                      ),
                                icon: const Icon(
                                  Icons.settings_outlined,
                                  size: 16,
                                ),
                                label: Text(labels.settings),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (setServer case final select?) ...[
                        const Divider(height: 1),
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: Text(labels.speechUseRemote),
                          subtitle: Text(
                            server != null ? selection : labels.speechSystemTts,
                          ),
                          value: server != null,
                          onChanged: !editable || awaiting
                              ? null
                              : (enabled) {
                                  if (enabled) {
                                    showServerPicker(
                                      context,
                                      current: server,
                                      onChanged: select,
                                    );
                                  } else {
                                    select(null);
                                  }
                                },
                        ),
                      ],
                      Padding(
                        padding: const EdgeInsets.only(bottom: Space.sm),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              shape: const StadiumBorder(),
                            ),
                            onPressed: awaiting || !editable
                                ? null
                                : () => showAudioStudio(
                                    context,
                                    onServerSelected: setServer,
                                  ),
                            icon: const Icon(
                              Icons.graphic_eq_rounded,
                              size: 18,
                            ),
                            label: Text(labels.appHomeStudio),
                          ),
                        ),
                      ),
                      if (server == null) ...[
                        sectionHeading(labels.voice),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              shape: const StadiumBorder(),
                              padding: const EdgeInsets.symmetric(
                                horizontal: Space.lg,
                                vertical: Space.md,
                              ),
                            ),
                            onPressed: awaiting
                                ? null
                                : () => showVoicePicker(
                                    context,
                                    repository: manager,
                                    engine: state.engine,
                                    voice: state.voice,
                                  ),
                            icon: const Icon(
                              Icons.record_voice_over_outlined,
                              size: 20,
                            ),
                            label: Text(
                              labels.selectVoice,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(
                            top: Space.xs,
                            bottom: Space.sm,
                          ),
                          child: Text(
                            state.voice.isEmpty
                                ? labels.systemDefault
                                : state.online
                                ? labels.voiceOnline(selectedVoice)
                                : labels.voiceOffline(selectedVoice),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ],
                    ],
                    const Divider(),
                    _VoiceSlider(
                      label: labels.readingSpeed,
                      value: state.rate,
                      onChanged: awaiting
                          ? null
                          : (v) => run(() => repository.configure(rate: v)),
                    ),
                    if (server == null ||
                        Theme.of(context).platform == TargetPlatform.android)
                      _VoiceSlider(
                        label: labels.pitch,
                        value: state.pitch,
                        onChanged: awaiting
                            ? null
                            : (v) => run(() => repository.configure(pitch: v)),
                      ),
                    const Divider(),
                    sectionHeading(labels.playback),
                    if (state.chapterId != null &&
                        state.phase != SpeechPhase.idle &&
                        state.phase != SpeechPhase.failed)
                      ActionTile(
                        icon: Icons.stop_rounded,
                        title: labels.stop,
                        onTap: awaiting
                            ? null
                            : () => run(
                                () => repository.command(SpeechAction.stop),
                              ),
                      ),
                    if (editable &&
                        state.hasPosition &&
                        recoverPosition != null)
                      ActionTile(
                        icon: Icons.restore_rounded,
                        title: labels.speechOlderPosition,
                        subtitle: labels.speechOlderHint,
                        onTap: awaiting ? null : recoverPosition,
                      ),
                    if (state.hasPosition)
                      ActionTile(
                        icon: Icons.history_rounded,
                        title: labels.speechClearPosition,
                        subtitle: labels.speechClearHint,
                        onTap: awaiting ? null : clearResume,
                      ),
                    if (setContinuous != null)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(labels.autoNextChapter),
                        value: continuous,
                        subtitle: Text(nextStatus ?? labels.speechAutomatic),
                        onChanged: awaiting ? null : setContinuous,
                      ),
                    if (prefs != null)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(labels.ttsPauseOnExit),
                        subtitle: Text(labels.ttsPauseOnExitSummary),
                        value: prefs.value.pauseOnExit,
                        onChanged: awaiting
                            ? null
                            : (v) => run(() => prefs.update(pauseOnExit: v)),
                      ),
                    if (readTranslated != null)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(labels.readTranslatedText),
                        subtitle: Text(
                          translated
                              ? labels.speechTranslated
                              : labels.speechOriginal,
                        ),
                        value: translated,
                        onChanged: awaiting ? null : readTranslated,
                      ),
                    if (prefs != null) ...[
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(labels.currentParagraphHighlight),
                        value: prefs.value.highlight,
                        onChanged: awaiting
                            ? null
                            : (v) => run(() => prefs.update(highlight: v)),
                      ),
                      if (prefs.value.highlight)
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: Text(labels.sentenceHighlighting),
                          subtitle: Text(
                            prefs.value.sentences
                                ? labels.speechSentences
                                : labels.speechParagraphs,
                          ),
                          value: prefs.value.sentences,
                          onChanged: awaiting
                              ? null
                              : (v) => run(() => prefs.update(sentences: v)),
                        ),
                    ],
                    const Divider(),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(labels.pageMode),
                      subtitle: Text(
                        paged ? labels.speechPages : labels.speechScroll,
                      ),
                      value: paged,
                      onChanged: setPaged,
                    ),
                    if (prefs != null)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text(labels.immersiveMode),
                        subtitle: Text(labels.ttsImmersiveSummary),
                        value: prefs.value.immersive,
                        onChanged: awaiting ? null : immersive,
                      ),
                    if (manageRules != null) ...[
                      const Divider(),
                      sectionHeading(labels.textReplacement),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            shape: const StadiumBorder(),
                            padding: const EdgeInsets.symmetric(
                              horizontal: Space.lg,
                              vertical: Space.md,
                            ),
                          ),
                          onPressed: awaiting ? null : manageRules,
                          icon: const Icon(
                            Icons.find_replace_rounded,
                            size: 18,
                          ),
                          label: Text(
                            labels.manageTextReplacements,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: Space.xs),
                        child: Text(
                          labels.readingRuleReplacementsHint,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                    const Divider(height: Space.xl),
                    if (prefs != null)
                      ListeningAppearance(
                        paper: paper,
                        reader: settings,
                        style: prefs.value.style,
                        save: (value) => run(() => prefs.update(style: value)),
                      )
                    else
                      settings.typeControls,
                    const Divider(height: Space.xl),
                    sectionHeading(labels.sleepTimer),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: Text(labels.speechEnableTimer),
                      subtitle: Text(
                        state.minutes == 0
                            ? labels.speechTimerHint
                            : labels.speechTimerMinutes(state.minutes),
                      ),
                      value: state.minutes > 0,
                      onChanged: sleepCallback == null
                          ? null
                          : (enabled) => sleepCallback(enabled ? 15 : 0),
                    ),
                    SleepTimerTile(
                      minutes: state.minutes,
                      deadline: state.sleepDeadline,
                      onChanged: sleepCallback,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VoiceSlider extends StatefulWidget {
  const _VoiceSlider({
    required this.label,
    required this.value,
    required this.onChanged,
  });
  final String label;
  final double value;
  final Future<void> Function(double)? onChanged;

  @override
  State<_VoiceSlider> createState() => _VoiceSliderState();
}

class _VoiceSliderState extends State<_VoiceSlider> {
  double? _drag;
  @override
  Widget build(BuildContext context) {
    final value = _drag ?? widget.value;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: Space.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: [
              Text(
                widget.label,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: colors.primary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.primaryContainer.withValues(alpha: .65),
                  borderRadius: Space.pill,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  child: Text(
                    context.l10n.voiceMultiplier(value),
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.onPrimaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          Semantics(
            label: widget.label,
            child: Slider(
              min: .5,
              max: 2,
              divisions: 15,
              value: value,
              semanticFormatterCallback: context.l10n.speechTimes,
              onChanged: widget.onChanged == null
                  ? null
                  : (v) => setState(() => _drag = v),
              onChangeEnd: (v) async {
                await widget.onChanged?.call(v);
                if (mounted) setState(() => _drag = null);
              },
            ),
          ),
        ],
      ),
    );
  }
}
