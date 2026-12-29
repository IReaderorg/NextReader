import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/reading_bottom_bar.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../reader/presentation/reader_navigation_controls.dart';
import 'audio_studio_page.dart';
import 'audio_cache_page.dart';
import 'listening_appearance.dart';
import '../domain/listening_book.dart';
import '../domain/listening_preferences.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import 'server_picker.dart';
import 'speech_messages.dart';
import 'sleep_timer.dart';
import '../domain/voices.dart';
import 'voice_picker.dart';
import 'voice_adjustments.dart';

class ListeningSettings extends StatelessWidget {
  const ListeningSettings({
    super.key,
    required this.state,
    required this.repository,
    required this.run,
    this.rateShortcut,
    required this.voiceManager,
    this.canChooseVoice,
    this.server,
    this.cacheChapter,
    this.cacheBook,
    this.cacheCurrent,
    this.cacheInvalidated,
    this.setServer,
    required this.preferences,
    required this.settings,
    required this.paper,
    required this.immersive,
    required this.readTranslated,
    required this.translated,
    this.translationMissing = false,
    required this.manageRules,
    required this.awaiting,
    required this.continuous,
    this.setAutoPlay,
    required this.setContinuous,
    required this.nextStatus,
    required this.paged,
    required this.setPaged,
    required this.clearResume,
    this.recoverPosition,
    this.onSleepTimer,
    this.chapterStop,
  });
  final SpeechState state;
  final SpeechRepository repository;
  final Future<void> Function(Future<void> Function()) run;
  final RateShortcut? rateShortcut;
  final VoiceRepository? voiceManager;
  final bool Function()? canChooseVoice;
  final SpeechServer? server;
  final Narration? cacheChapter;
  final ListeningBook? cacheBook;
  final bool Function()? cacheCurrent;
  final Listenable? cacheInvalidated;
  final ValueChanged<SpeechServer?>? setServer;
  final ListeningPreferences? preferences;
  final ReadingPreferences settings, paper;
  final ValueChanged<bool> immersive;
  final ValueChanged<bool>? readTranslated;
  final bool translated;
  final bool translationMissing;
  final VoidCallback? manageRules;
  final bool awaiting, continuous, paged;
  final ValueChanged<bool>? setAutoPlay;
  final ValueChanged<bool>? setContinuous;
  final String? nextStatus;
  final ValueChanged<bool> setPaged;
  final VoidCallback clearResume;
  final VoidCallback? recoverPosition;
  final ValueChanged<int>? onSleepTimer;
  final ChapterStopOption? chapterStop;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final theme = Theme.of(context);
    final prefs = preferences;
    final editable =
        state.phase == SpeechPhase.idle || state.phase == SpeechPhase.failed;
    final address = server == null ? null : Uri.tryParse(server!.address);
    final validServer =
        address != null &&
        (address.scheme == 'https' || address.scheme == 'http') &&
        address.host.isNotEmpty &&
        address.userInfo.isEmpty;
    bool canBrowse(Narration chapter) =>
        !awaiting &&
        !settings.incognito &&
        validServer &&
        cacheInvalidated != null &&
        cacheBook?.remember != false &&
        chapter.remember &&
        chapter.text.isNotEmpty &&
        (state.phase == SpeechPhase.speaking ||
            state.phase == SpeechPhase.paused) &&
        state.chapterId == chapter.id;
    final selection = server == null
        ? (state.engine.isEmpty ? labels.systemDefault : state.engine)
        : !validServer
        ? server!.kind.label(labels)
        : labels.readerOptionValue(
            server!.kind.label(labels),
            '\u2066${address.origin}\u2069',
          );
    final selectedVoice = state.voices[state.voice] ?? state.voice;
    final engineSummary = [
      selection,
      labels.speechTimes(state.rate),
    ].join(' · ');
    final playbackSummary = [
      if (setContinuous != null)
        continuous ? labels.autoNextChapter : labels.listeningStopAtChapterEnd,
      if (translated) labels.speechTranslated,
    ].join(' · ');
    final displaySummary = [
      paged ? labels.speechPages : labels.speechScroll,
      if (prefs?.value.immersive == true) labels.immersiveMode,
    ].join(' · ');
    final appearanceSummary = prefs == null
        ? null
        : prefs.value.style.custom
        ? labels.voiceCustomColors
        : labels.voiceAppTheme;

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
              child: CollapsibleSettingsScope(
                collapseSecondary: true,
                child: SingleChildScrollView(
                  padding: Space.sheet,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      CollapsibleSettingsCard(
                        storageId: 'tts-section-engine',
                        icon: Icons.record_voice_over_outlined,
                        title: labels.ttsEngine,
                        subtitle: engineSummary,
                        initiallyExpanded: true,
                        children: [
                          if (voiceManager != null || setServer != null) ...[
                            ActionTile(
                              icon: Icons.settings_voice_outlined,
                              title: labels.currentEngine,
                              subtitle: [
                                selection,
                                if (server case final remote?) ...[
                                  if (remote.kind == ServerKind.openai &&
                                      remote.model.isNotEmpty)
                                    remote.model,
                                  if (remote.kind != ServerKind.gradio &&
                                      remote.speaker.isNotEmpty)
                                    remote.speaker,
                                ],
                                if (!editable && setServer != null)
                                  labels.speechStopToChange,
                              ].join('\n'),
                              onTap: !editable || awaiting || setServer == null
                                  ? null
                                  : () => showServerPicker(
                                      context,
                                      current: server,
                                      onChanged: setServer!,
                                    ),
                            ),
                            if (server == null && voiceManager != null)
                              ActionTile(
                                icon: Icons.record_voice_over_outlined,
                                title: labels.selectVoice,
                                subtitle: state.voice.isEmpty
                                    ? labels.systemDefault
                                    : state.online
                                    ? labels.voiceOnline(selectedVoice)
                                    : labels.voiceOffline(selectedVoice),
                                onTap: awaiting
                                    ? null
                                    : () => showVoicePicker(
                                        context,
                                        repository: voiceManager!,
                                        engine: state.engine,
                                        voice: state.voice,
                                        active: canChooseVoice,
                                      ),
                              ),
                          ],
                          VoiceAdjustments(
                            state: state,
                            rateShortcut: rateShortcut,
                            server: server,
                            awaiting: awaiting,
                            repository: repository,
                            run: run,
                          ),
                          if (voiceManager != null || setServer != null) ...[
                            const Divider(),
                            ActionTile(
                              icon: Icons.graphic_eq_rounded,
                              title: labels.appHomeStudio,
                              onTap: awaiting || !editable
                                  ? null
                                  : () => showAudioStudio(
                                      context,
                                      onServerSelected: setServer,
                                    ),
                            ),
                            if (cacheChapter case final chapter?)
                              ActionTile(
                                icon: Icons.audio_file_outlined,
                                title: labels.listeningCache,
                                subtitle: canBrowse(chapter)
                                    ? labels.listeningCacheReadOnly
                                    : server?.offline == true
                                    ? labels.listeningOffline
                                    : labels.listeningDownload,
                                onTap:
                                    awaiting ||
                                        (!editable && !canBrowse(chapter))
                                    ? null
                                    : () async {
                                        if (editable
                                            ? cacheCurrent?.call() == false
                                            : !canBrowse(chapter)) {
                                          return;
                                        }
                                        final result = await showAudioCache(
                                          context,
                                          readOnly: !editable,
                                          chapter: chapter,
                                          server: server,
                                          book: cacheBook,
                                          current: cacheCurrent,
                                          invalidated: cacheInvalidated,
                                        );
                                        if (editable &&
                                            context.mounted &&
                                            result != null &&
                                            cacheCurrent?.call() != false) {
                                          setServer?.call(result);
                                        }
                                      },
                              ),
                          ],
                        ],
                      ),
                      const SizedBox(height: Space.sm),
                      CollapsibleSettingsCard(
                        storageId: 'tts-section-playback',
                        icon: Icons.play_circle_outline_rounded,
                        title: labels.playback,
                        subtitle: playbackSummary.isEmpty
                            ? null
                            : playbackSummary,
                        initiallyExpanded: true,
                        children: [
                          if (state.chapterId != null &&
                              state.phase != SpeechPhase.idle &&
                              state.phase != SpeechPhase.failed)
                            ActionTile(
                              icon: Icons.stop_rounded,
                              title: labels.stop,
                              onTap: awaiting
                                  ? null
                                  : () => run(
                                      () =>
                                          repository.command(SpeechAction.stop),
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
                          if (state.hasPosition && !settings.incognito)
                            ActionTile(
                              icon: Icons.history_rounded,
                              title: labels.speechClearPosition,
                              subtitle: labels.speechClearHint,
                              onTap: awaiting ? null : clearResume,
                            ),
                          SleepTimerTile(
                            minutes: state.minutes,
                            deadline: state.sleepDeadline,
                            onChanged: sleepCallback,
                            chapterStop: chapterStop,
                          ),
                          if (prefs != null && setAutoPlay != null)
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: Text(labels.listeningAutoPlay),
                              subtitle: Text(labels.listeningAutoPlayHint),
                              value: prefs.value.autoPlay,
                              onChanged: awaiting ? null : setAutoPlay,
                            ),
                          if (setContinuous != null)
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: Text(labels.autoNextChapter),
                              value: continuous,
                              subtitle: chapterStop?.enabled == true
                                  ? null
                                  : Text(
                                      nextStatus ??
                                          (continuous
                                              ? labels.speechAutomatic
                                              : labels
                                                    .listeningStopAtChapterEnd),
                                    ),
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
                                  : (v) =>
                                        run(() => prefs.update(pauseOnExit: v)),
                            ),
                          if (readTranslated != null)
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: Text(labels.readTranslatedText),
                              subtitle: Text(
                                [
                                  translated
                                      ? labels.speechTranslated
                                      : labels.speechOriginal,
                                  if (translationMissing)
                                    labels.speechTranslationUnavailable
                                  else if (translated)
                                    labels.speechOnlySavedHint,
                                  if (translated && setContinuous == null)
                                    labels.speechLocalAutoNextHint,
                                ].join('\n'),
                              ),
                              value: translated,
                              onChanged: awaiting ? null : readTranslated,
                            ),
                        ],
                      ),
                      const SizedBox(height: Space.sm),
                      CollapsibleSettingsCard(
                        storageId: 'tts-section-display',
                        icon: Icons.display_settings_rounded,
                        title: labels.displaySettings,
                        subtitle: displaySummary,
                        initiallyExpanded: true,
                        children: [
                          if (prefs != null) ...[
                            HighlightControls(
                              prefs: prefs,
                              awaiting: awaiting,
                              run: run,
                            ),
                            const Divider(),
                          ],
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            title: Text(labels.pageMode),
                            subtitle: Text(
                              paged ? labels.speechPages : labels.speechScroll,
                            ),
                            value: paged,
                            onChanged: awaiting ? null : setPaged,
                          ),
                          if (prefs != null)
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              title: Text(labels.immersiveMode),
                              subtitle: Text(labels.ttsImmersiveSummary),
                              value: prefs.value.immersive,
                              onChanged: awaiting ? null : immersive,
                            ),
                          ListenableBuilder(
                            listenable: settings,
                            builder: (context, _) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                settings.wakeControl(
                                  context,
                                  padding: EdgeInsets.zero,
                                ),
                                if (!paged)
                                  ReaderScrollbarControls(settings: settings),
                              ],
                            ),
                          ),
                          if (manageRules != null)
                            ActionTile(
                              icon: Icons.find_replace_rounded,
                              title: labels.manageTextReplacements,
                              subtitle: labels.readingRuleReplacementsHint,
                              onTap: awaiting ? null : manageRules,
                            ),
                        ],
                      ),
                      const SizedBox(height: Space.sm),
                      CollapsibleSettingsCard(
                        storageId: 'tts-section-appearance',
                        icon: Icons.palette_outlined,
                        title: labels.colorTheme,
                        subtitle: appearanceSummary,
                        initiallyExpanded: false,
                        children: [
                          if (prefs != null)
                            ListeningAppearance(
                              paper: paper,
                              reader: settings,
                              options: prefs.value,
                              save: (value) =>
                                  run(() => prefs.update(style: value)),
                            )
                          else
                            settings.typeControls,
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
