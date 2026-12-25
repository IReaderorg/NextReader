import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../library/domain/library.dart';
import '../../library/presentation/chapter_drawer.dart';
import '../../reader/domain/reader_options.dart';
import '../../reader/display.dart';
import '../../security/security_controller.dart';
import '../../statistics/reading_activity.dart';
import '../../translation/translation.dart';
import '../domain/listening_book.dart';
import '../domain/playback_controls.dart';
import '../domain/listening_preferences.dart';
import '../domain/narration_sequence.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import 'server_picker.dart';
import 'speech_messages.dart';
import '../domain/voices.dart';
import '../speech_services.dart';
import 'listening_settings.dart';
import 'listening_text.dart';
import 'text_windows.dart';
import 'playback_bar.dart';
import 'sleep_timer.dart';

export '../domain/speech.dart' show Narration, NarrationLoader;
export '../speech_services.dart' show speechSupported;
export 'spoken_paragraph.dart' show spokenParagraphs;

Future<void> showListeningPlayer(
  BuildContext context, {
  required Book book,
  required LibraryRepository library,
  required List<ChapterInfo> chapters,
  required int index,
  required Chapter original,
  required Chapter displayed,
  Chapter? prepared,
  required String? translated,
  required bool showOriginal,
  required ReadingPreferences settings,
}) async {
  if (!speechSupported) return;
  final route = ModalRoute.of(context);
  final security = SecurityScope.maybeOf(context);
  final generation = security?.coverSession;
  final private = settings.incognito;
  bool current() =>
      context.mounted &&
      route?.isCurrent == true &&
      security?.sealed != true &&
      security?.coverSession == generation &&
      settings.incognito == private;
  if (!current()) return;
  final sessions = StatisticsScope.of(context);
  final source = ListeningBook(
    book: book,
    index: index,
    chapters: chapters,
    original: original,
    remember: !private,
    displayed: displayed,
    prepared: prepared,
    translated: translated,
    readTranslatedAloud: settings.readTranslatedAloud,
    saved: savedTranslations,
    showOriginal: showOriginal,
    read: (position) => library.read(book.id, position),
    prepare: (text) => applyReadingRules(bookId: book.id, text: text),
    register: (narration, index) =>
        sessions?.register(narration, (bookId: book.id, index: index)),
  );
  await listeningPreferences.load();
  if (!context.mounted || !current()) return;
  var server = speechServers.forBook(book.id);
  if (server == null && speechServersSupported) {
    try {
      server = (await audioStudioStore.load()).active?.server;
    } on SynthesisFailure catch (failure) {
      if (!context.mounted || !current()) return;
      final labels = context.l10n;
      final useSystem = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(labels.ttsEngine),
          content: Text(failure.issue.profileMessage(labels)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(labels.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(labels.speechSystemTts),
            ),
          ],
        ),
      );
      if (useSystem != true) return;
    }
  }
  if (!context.mounted || !current()) return;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => SpeechSheet(
        chapter: source.opened,
        repository: speechRepository,
        sequence: speechSequence,
        voiceManager: voiceRepository,
        serversEnabled: speechServersSupported,
        activeServer: server,
        preferences: listeningPreferences,
        book: source,
        settings: settings,
        loadNextChapter: source.load,
        chapterAvailable: source.available,
      ),
    ),
  );
}

class SpeechSheet extends StatefulWidget {
  const SpeechSheet({
    super.key,
    required this.chapter,
    required this.repository,
    this.loadNextChapter,
    this.chapterAvailable,
    this.sequence,
    this.book,
    this.settings,
    this.voiceManager,
    this.serversEnabled = false,
    this.activeServer,
    this.preferences,
  });
  final Narration chapter;
  final ListeningBook? book;
  final ReadingPreferences? settings;
  final SpeechRepository repository;
  final NarrationLoader? loadNextChapter;
  final bool Function(int offset)? chapterAvailable;
  final NarrationSequence? sequence;
  final VoiceRepository? voiceManager;
  final bool serversEnabled;
  final SpeechServer? activeServer;
  final ListeningPreferences? preferences;

  @override
  State<SpeechSheet> createState() => _SpeechSheetState();
}

class _SpeechSheetState extends State<SpeechSheet> with WidgetsBindingObserver {
  bool _visible = false;
  SecurityController? _security;
  (int, int)? _privacy;
  late final _display = DisplayRequest(
    onUnavailable: () {
      if (mounted && _visible && _security?.sealed != true && !_leaving) {
        notify(context, context.l10n.readerWakeDenied);
      }
    },
  );

  void _syncWake() {
    if (!_canQueueLocal()) _controls.revokeLocal();
    _display.update(
      _visible &&
          !_leaving &&
          _settings.keepScreenOn &&
          _security?.sealed != true &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    );
  }

  bool _canQueueLocal() =>
      mounted &&
      !_leaving &&
      !_settings.incognito &&
      _server == null &&
      _security?.sealed != true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void _privacyChanged() {
    final owner = _security;
    final session = owner == null
        ? null
        : (owner.coverSession, owner.artRevision);
    if (_privacy != session || owner?.sealed == true) _controls.revokeLocal();
    _privacy = session;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    if (!identical(owner, _security)) {
      _controls.revokeLocal();
      _security?.removeListener(_privacyChanged);
      _security = owner;
      _security?.addListener(_privacyChanged);
      _privacyChanged();
    }
    _visible = ModalRoute.isCurrentOf(context) ?? true;
    _syncWake();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _controls.revokeLocal();
    _syncWake();
  }

  final _scaffold = GlobalKey<ScaffoldState>();
  late final _settings = widget.settings ?? ReadingPreferences(null);
  late final _paper = ReadingPreferences.preview(_settings);
  StreamSubscription<ListeningOptions>? _preferenceChanges;
  late final _controls = PlaybackControls(
    opened: widget.chapter,
    repository: widget.repository,
    book: widget.book,
    preferences: widget.preferences,
    sequence: widget.sequence,
    load: widget.loadNextChapter,
    available: widget.chapterAvailable,
    allowLocal: _canQueueLocal,
  );
  TextWindows? _follow;
  bool _fullscreen = false;
  bool _paged = false;
  bool _leaving = false;
  String Function(AppStrings)? _failure;
  bool _translationMissing = false;
  bool _busy = false;
  String? _olderFor;
  late SpeechServer? _server = widget.activeServer;
  late final StreamSubscription<void> _updates;
  // Back can arrive after a playback event but before StreamBuilder draws it.
  SpeechState? _latest;
  late final Stream<SpeechState> _states = widget.repository.changes.map(
    (state) => _latest = state,
  );

  @override
  void initState() {
    super.initState();
    _fullscreen = widget.preferences?.value.immersive ?? false;
    WidgetsBinding.instance.addObserver(this);
    _settings.addListener(_syncWake);
    _settings.addListener(_syncPaper);
    readingRulesChanged.addListener(_controls.revokeLocal);
    _preferenceChanges = widget.preferences?.changes.listen((options) {
      if (!options.autoNext) _controls.revokeLocal();
      _syncPaper();
    });
    _syncPaper();
    _updates = _controls.sequence.updates.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _security?.removeListener(_privacyChanged);
    _settings.removeListener(_syncWake);
    readingRulesChanged.removeListener(_controls.revokeLocal);
    _display.update(false);
    _controls.detach();
    unawaited(_updates.cancel());
    unawaited(_preferenceChanges?.cancel());
    _settings.removeListener(_syncPaper);
    _paper.dispose();
    if (widget.settings == null) _settings.dispose();
    super.dispose();
  }

  // Reuse the reader's text layout and style controls with playback-local
  // size, alignment and palette. Changes here never overwrite reading paper.
  void _syncPaper() {
    final style = (widget.preferences?.value ?? const ListeningOptions()).style;
    _paper.size = style.size.toDouble();
    _paper.serif = _settings.serif;
    _paper.leading = _settings.leading;
    unawaited(
      _paper.saveReaderOptions(
        _settings.readerOptions.copyWith(
          textShadow: false,
          alignment: style.alignment,
          paper: style.custom ? style.background : null,
          ink: style.custom ? style.other : null,
        ),
      ),
    );
  }

  bool Function() _permission() {
    final security = _security;
    final generation = security?.coverSession;
    final private = _settings.incognito;
    return () =>
        mounted &&
        !_leaving &&
        identical(security, _security) &&
        security?.sealed != true &&
        security?.coverSession == generation &&
        _settings.incognito == private &&
        (widget.settings == null || widget.book?.remember != private);
  }

  Future<void> _textVersion({
    required bool translated,
    bool request = false,
    bool rules = false,
  }) async {
    final source = widget.book!;
    final offset = _controls.offset;
    final chapter = _controls.selected;
    final permitted = _permission();
    bool same() =>
        permitted() &&
        offset == _controls.offset &&
        chapter.id == _controls.selected.id;
    if (!same()) return;
    if (rules || request) _controls.revokeLocal();
    String? added;
    if (request) {
      final raw = await source.raw(offset);
      if (!mounted || !same()) return;
      added = await showChapterTranslation(
        context,
        bookId: source.book.id,
        title: raw.title,
        text: raw.text,
      );
      if (added == null) return;
    } else if (rules) {
      bool changed = false;
      void invalidate() => changed = true;
      readingRulesChanged.addListener(invalidate);
      try {
        await showTranslationSettings(
          context,
          bookId: source.book.id,
          bookTitle: source.book.title,
        );
      } finally {
        readingRulesChanged.removeListener(invalidate);
      }
      if (!changed) return;
    }
    if (!same()) return;
    await _controls.replaceText(
      useTranslation: translated,
      added: added,
      rulesChanged: rules,
      permitted: permitted,
    );
    if (!request && !rules && permitted()) {
      try {
        await _settings.update(readTranslatedAloud: translated);
      } catch (_) {
        throw const ListeningSaveFailure();
      }
    }
  }

  Future<void> _toggle() async {
    final target = _server;
    final permitted = _permission();
    final id = _controls.selected.id;
    if (!permitted()) return;
    if (target != null &&
        !target.offline &&
        _controls.action == SpeechAction.start) {
      final approved = await confirmSynthesis(context, target);
      if (!approved ||
          !permitted() ||
          _controls.selected.id != id ||
          _server != target ||
          _controls.action != SpeechAction.start) {
        return;
      }
    }
    await _controls.toggle(server: target, permitted: permitted);
  }

  Future<void> _run(Future<void> Function() command) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failure = null;
      _translationMissing = false;
    });
    try {
      await command();
    } on PlaybackFailure catch (failure) {
      _failure = (labels) => switch (failure) {
        PlaybackFailure.unavailable => labels.speechMissingChapter,
        PlaybackFailure.stale => labels.speechMoved,
        PlaybackFailure.olderMissing => labels.speechOlderMissing,
      };
    } on MissingListeningTranslation {
      _translationMissing = true;
      _failure = (labels) => labels.speechTranslationUnavailable;
    } on ListeningSaveFailure {
      _failure = (labels) => labels.speechPreference;
    } on SynthesisFailure catch (error) {
      _failure = error.issue.message;
    } on PlatformException {
      _failure = (labels) => labels.speechUnavailable;
    } on ArgumentError {
      _failure = (labels) => labels.speechEmptyChapter;
    } on MissingPluginException {
      _failure = (labels) => labels.speechUnsupported;
    } catch (_) {
      _failure = (labels) => labels.speechLoadFailed;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ReadingScope(
    preferences: _paper,
    child: ListenableBuilder(
      listenable: _paper,
      builder: (context, _) => StreamBuilder<SpeechState>(
        stream: _states,
        initialData: _controls.sequence.latest,
        builder: _player,
      ),
    ),
  );

  Widget _player(BuildContext context, AsyncSnapshot<SpeechState> event) {
    final theme = Theme.of(context);
    final labels = context.l10n;
    final prefs = widget.preferences;
    final options = prefs?.value ?? const ListeningOptions();
    final book = widget.book;
    final state = event.data ?? const SpeechState();
    _controls.update(state);
    final continued = _controls.continued;
    final active = _controls.active;
    final action = _controls.action;
    final playing = action == SpeechAction.pause;
    final awaiting = !event.hasData || _busy;
    final passages = _controls.passages;
    final cursor = _controls.cursor;
    if (_follow?.text != passages.text) {
      _follow = TextWindows(passages.text, step: 256);
    }
    final mergedEnd = active && state.offset == cursor ? state.mergedEnd : null;
    final target = passages.highlightAt(
      cursor,
      mergedEnd,
      sentence: options.sentences,
    );
    final focus = mergedEnd != null && mergedEnd > cursor
        ? target
        : _follow!.focus(cursor, target);
    final issue =
        _failure?.call(labels) ??
        (_server?.offline == true && state.phase == SpeechPhase.failed
            ? labels.listeningMissing
            : state.serverIssue?.message(labels)) ??
        (state.error == 'speech.voice'
            ? labels.voiceChooseFailed
            : event.hasError ||
                  state.error != null ||
                  state.phase == SpeechPhase.failed
            ? _server == null
                  ? labels.speechUnsupported
                  : labels.speechUnavailable
            : null);
    final other =
        !active &&
        state.title.isNotEmpty &&
        (state.phase == SpeechPhase.speaking ||
            state.phase == SpeechPhase.paused);
    final label = switch (action) {
      SpeechAction.pause => labels.pause,
      SpeechAction.resume => labels.resume,
      _ => labels.play,
    };

    void toggleControls() => setState(() => _fullscreen = !_fullscreen);
    void select(int target) =>
        _run(() => _controls.jump(target, permitted: _permission()));
    VoidCallback? jump(int direction) {
      final target = _controls.offset + direction;
      return awaiting || !_controls.canJump(target)
          ? null
          : () => select(target);
    }

    VoidCallback? step(bool forward) {
      final adjacent = awaiting ? null : _controls.step(forward);
      return adjacent == null ? null : () => _run(adjacent);
    }

    final title = book == null
        ? _controls.selected.title
        : book.chapters[book.index + _controls.offset].title;
    return PopScope<void>(
      onPopInvokedWithResult: (popped, _) {
        if (!popped || _leaving) return;
        _leaving = true;
        final latest = _latest ?? state;
        _controls.update(latest);
        _controls.detach();
        unawaited(
          prefs?.leave(widget.repository, latest, matches: _controls.active),
        );
      },
      child: Scaffold(
        key: _scaffold,
        onEndDrawerChanged: _settingsOpened,
        drawer: book == null
            ? null
            : ChapterDrawer(
                chapters: book.chapters,
                current: book.index + _controls.offset,
                canOpen: (index) => book.available(index - book.index),
                onSelect: awaiting
                    ? null
                    : (index) {
                        final offset = index - book.index;
                        if (offset != _controls.offset) select(offset);
                      },
              ),
        endDrawer: ListeningSettings(
          state: state,
          repository: widget.repository,
          run: _run,
          voiceManager: widget.voiceManager,
          server: _server,
          cacheChapter: _controls.selected,
          setServer: widget.serversEnabled
              ? (value) => setState(() => _server = value)
              : null,
          preferences: prefs,
          settings: _settings,
          paper: _paper,
          immersive: (value) => _run(() async {
            await prefs?.update(immersive: value);
            _fullscreen = value;
          }),
          translated: _controls.translated,
          translationMissing: _translationMissing,
          readTranslated:
              book == null ||
                  (book.saved == null &&
                      book.translationAt(_controls.offset) == null)
              ? null
              : (v) => _run(() => _textVersion(translated: v)),
          manageRules: book == null
              ? null
              : () => _run(() => _textVersion(translated: false, rules: true)),
          awaiting: awaiting,
          continuous: _controls.automatic,
          setContinuous: !_controls.canContinue
              ? null
              : (value) => _run(
                  () =>
                      _controls.setContinuous(value, permitted: _permission()),
                ),
          nextStatus: continued && _controls.sequence.loadFailed
              ? _controls.translated
                    ? labels.speechLocalAutoNextStopped
                    : labels.speechNextFailed
              : continued && _controls.sequence.lastChapter
              ? labels.speechLast
              : _controls.translated
              ? labels.speechLocalAutoNextHint
              : null,
          paged: prefs?.value.paged ?? _paged,
          setPaged: (value) => _run(() async {
            await prefs?.update(paged: value);
            _paged = value;
          }),
          clearResume: _clearResume,
          recoverPosition: _olderFor == _controls.selected.id
              ? _recoverPosition
              : null,
          onSleepTimer: awaiting
              ? null
              : (value) =>
                    _run(() => widget.repository.configure(minutes: value)),
        ),
        appBar: _fullscreen
            ? null
            : AppBar(
                leading: const BackButton(),
                titleSpacing: 0,
                title: Text(
                  title,
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  if (book != null)
                    IconButton(
                      icon: const Icon(Icons.format_list_numbered_rounded),
                      tooltip: labels.content,
                      onPressed: () => _scaffold.currentState?.openDrawer(),
                    ),
                  IconButton(
                    icon: const Icon(Icons.fullscreen_rounded),
                    tooltip: labels.fullscreen,
                    onPressed: toggleControls,
                  ),
                  if (book != null)
                    IconButton(
                      icon: Icon(
                        Icons.translate_rounded,
                        color: _controls.translated
                            ? theme.colorScheme.primary
                            : null,
                      ),
                      tooltip: labels.translateChapter,
                      onPressed: awaiting
                          ? null
                          : () => _run(
                              () =>
                                  _textVersion(translated: true, request: true),
                            ),
                    ),
                  SleepTimerTile(
                    minutes: state.minutes,
                    deadline: state.sleepDeadline,
                    compact: true,
                    onChanged: awaiting
                        ? null
                        : (value) => _run(
                            () => widget.repository.configure(minutes: value),
                          ),
                  ),
                ],
              ),
        body: Column(
          children: [
            if ((_busy || (active && state.phase == SpeechPhase.preparing)) &&
                ModalRoute.isCurrentOf(context) != false)
              const LinearProgressIndicator(),
            if (issue != null || other)
              Semantics(
                liveRegion: true,
                child: Text(
                  issue ?? labels.speechReplacePlaying(state.title),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: issue == null ? null : theme.colorScheme.error,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            Expanded(
              child: ListeningText(
                key: ValueKey(_controls.selected.id),
                passages: passages,
                offset: cursor,
                focus: focus,
                highlight: options.highlight,
                followSpeech: options.followSpeech,
                settings: _paper,
                style: options.style,
                paged: prefs?.value.paged ?? _paged,
                translated: book?.isTranslated == true,
                onSeek: (offset) {
                  if (!awaiting) _run(() => _controls.seek(offset));
                },
                onBoundary: (action) {
                  jump(action == ReadingAction.forward ? 1 : -1)?.call();
                },
                fullscreen: _fullscreen,
                toggleControls: toggleControls,
              ),
            ),
          ],
        ),
        bottomNavigationBar: _fullscreen
            ? null
            : PlaybackBar(
                label: label,
                playing: playing,
                toggle: awaiting ? null : () => _run(_toggle),
                previousChapter: jump(-1),
                nextChapter: jump(1),
                previousParagraph: step(false),
                nextParagraph: step(true),
                settings: () => _scaffold.currentState?.openEndDrawer(),
              ),
      ),
    );
  }

  Future<void> _settingsOpened(bool open) async {
    if (!open) {
      if (_olderFor != null) setState(() => _olderFor = null);
      return;
    }
    final id = _controls.selected.id;
    try {
      if (await _controls.hasPreviousPosition() &&
          mounted &&
          _scaffold.currentState?.isEndDrawerOpen == true) {
        setState(() => _olderFor = id);
      }
    } on MissingPluginException {
      // An older host has no explicit recovery operation.
    } on PlatformException {
      if (mounted) {
        setState(() => _failure = (labels) => labels.speechUnavailable);
      }
    }
  }

  Future<void> _recoverPosition() async {
    _scaffold.currentState?.closeEndDrawer();
    await _run(
      () => _controls.recoverPosition(() {
        final labels = context.l10n;
        return confirmReaderAction(
          context,
          labels.speechOlderConfirm,
          labels.speechOlderDuplicate,
          action: labels.speechOlderUse,
        );
      }),
    );
  }

  Future<void> _clearResume() async {
    final labels = context.l10n;
    final confirmed = await confirmReaderAction(
      context,
      labels.speechConfirmClear,
      labels.speechClearDetail,
      action: labels.clear,
    );
    if (mounted && confirmed) {
      await _run(() => widget.repository.command(SpeechAction.clearResume));
    }
  }
}
