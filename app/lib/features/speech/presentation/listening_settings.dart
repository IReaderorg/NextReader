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

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    final prefs = preferences;
    final editable =
        state.phase == SpeechPhase.idle || state.phase == SpeechPhase.failed;
    final selection = server == null
        ? (state.engine.isEmpty ? labels.systemDefault : state.engine)
        : '${engineName(server!.kind)} · ${server!.service.origin}';
    return Drawer(
      width: MediaQuery.sizeOf(context).width.clamp(0, 460).toDouble(),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.only(start: Space.page),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      labels.ttsSettings,
                      style: theme.textTheme.titleLarge,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const CloseButton(),
                ],
              ),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: Space.sheet,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (voiceManager case final manager?) ...[
                      Text(
                        labels.ttsEngine,
                        style: theme.textTheme.titleMedium,
                      ),
                      if (setServer case final select?)
                        ActionTile(
                          icon: Icons.settings_voice_outlined,
                          title: labels.currentEngine,
                          subtitle: editable
                              ? selection
                              : '$selection\nStop playback to change engines.',
                          onTap: !editable || awaiting
                              ? null
                              : () => showServerPicker(
                                  context,
                                  current: server,
                                  onChanged: select,
                                ),
                        )
                      else
                        ListTile(
                          title: Text(labels.currentEngine),
                          subtitle: Text(selection),
                        ),
                      if (server == null)
                        ActionTile(
                          icon: Icons.record_voice_over_outlined,
                          title: labels.selectVoice,
                          subtitle: state.voice.isEmpty
                              ? labels.systemDefault
                              : '${state.voices[state.voice] ?? state.voice} · ${state.online ? labels.online : labels.offline}',
                          onTap: awaiting
                              ? null
                              : () => showVoicePicker(
                                  context,
                                  repository: manager,
                                  engine: state.engine,
                                  voice: state.voice,
                                ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: Space.sm),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: OutlinedButton.icon(
                            onPressed: awaiting
                                ? null
                                : () => showAudioStudio(context),
                            icon: const Icon(
                              Icons.graphic_eq_rounded,
                              size: 18,
                            ),
                            label: const Text('Audio Studio'),
                          ),
                        ),
                      ),
                    ],
                    Text(labels.playback, style: theme.textTheme.titleMedium),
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
                    if (state.hasPosition)
                      ActionTile(
                        icon: Icons.history_rounded,
                        title: 'Clear listening position',
                        subtitle:
                            'Forget every book’s saved position on this device',
                        onTap: awaiting ? null : clearResume,
                      ),
                    if (setContinuous != null)
                      SwitchListTile(
                        title: Text(labels.autoNextChapter),
                        value: continuous,
                        subtitle: nextStatus == null ? null : Text(nextStatus!),
                        onChanged: awaiting ? null : setContinuous,
                      ),
                    if (readTranslated != null)
                      SwitchListTile(
                        title: Text(labels.readTranslatedText),
                        value: translated,
                        onChanged: awaiting ? null : readTranslated,
                      ),
                    if (prefs != null) ...[
                      SwitchListTile(
                        title: Text(labels.ttsPauseOnExit),
                        subtitle: Text(labels.ttsPauseOnExitSummary),
                        value: prefs.value.pauseOnExit,
                        onChanged: awaiting
                            ? null
                            : (v) => run(() => prefs.update(pauseOnExit: v)),
                      ),
                      SwitchListTile(
                        title: Text(labels.currentParagraphHighlight),
                        value: prefs.value.highlight,
                        onChanged: awaiting
                            ? null
                            : (v) => run(() => prefs.update(highlight: v)),
                      ),
                      if (prefs.value.highlight)
                        SwitchListTile(
                          title: Text(labels.sentenceHighlighting),
                          value: prefs.value.sentences,
                          onChanged: awaiting
                              ? null
                              : (v) => run(() => prefs.update(sentences: v)),
                        ),
                    ],
                    const Divider(),
                    SwitchListTile(
                      title: Text(labels.pageMode),
                      value: paged,
                      onChanged: setPaged,
                    ),
                    if (prefs != null)
                      SwitchListTile(
                        title: Text(labels.immersiveMode),
                        subtitle: Text(labels.ttsImmersiveSummary),
                        value: prefs.value.immersive,
                        onChanged: awaiting ? null : immersive,
                      ),
                    if (manageRules != null)
                      ActionTile(
                        icon: Icons.find_replace_rounded,
                        title: labels.manageTextReplacements,
                        onTap: awaiting ? null : manageRules,
                      ),
                    const SizedBox(height: Space.lg),
                    if (prefs != null)
                      ListeningAppearance(
                        paper: paper,
                        reader: settings,
                        style: prefs.value.style,
                        save: (value) => run(() => prefs.update(style: value)),
                      )
                    else
                      settings.typeControls,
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
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          children: [
            Text(widget.label, style: type.titleMedium),
            Text('${value.toStringAsFixed(1)}×', style: type.labelLarge),
          ],
        ),
        Semantics(
          label: widget.label,
          child: Slider(
            min: .5,
            max: 2,
            divisions: 15,
            value: value,
            semanticFormatterCallback: (v) => '${v.toStringAsFixed(1)} times',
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
    );
  }
}
