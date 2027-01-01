import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../design/controls.dart';
import '../../../design/motion.dart' show LoadingBar;
import '../../../design/reading_bottom_bar.dart' show readingTopBarShape;
import '../../../design/theme.dart' show Space;
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../downloads/download_services.dart' show DownloadScope;
import '../../library/domain/library.dart';
import '../../library/domain/notebook.dart' show TextHit, TextResults;
import '../../library/presentation/chapter_drawer.dart';
import '../../reader/domain/reader_options.dart';
import '../../reader/display.dart';
import '../../security/security_controller.dart';
import '../../sources/domain/source.dart' show SourceFailure, SourceIssue;
import '../../sources/source_labels.dart';
import '../../statistics/reading_activity.dart';
import '../../translation/translation.dart';
import '../domain/listening_book.dart';
import '../domain/listening_catalog.dart';
import '../domain/playback_controls.dart';
import '../domain/listening_preferences.dart';
import '../domain/listening_style.dart';
import '../domain/narration_sequence.dart';
import '../domain/passage.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/speech_server.dart';
import 'server_picker.dart';
import 'speech_messages.dart';
import '../domain/voices.dart';
import '../speech_services.dart';
import 'listening_settings.dart';
import 'listening_text.dart';
import 'spoken_paragraph.dart' show withReaderHighlightsHidden;
import 'text_windows.dart';
import 'playback_bar.dart';
import 'sleep_timer.dart';

export '../domain/speech.dart' show Narration, NarrationLoader;
export '../speech_services.dart' show speechSupported;
export 'spoken_paragraph.dart' show spokenParagraphs;

part 'spoken_find.dart';

typedef _ReadPoint = ({Narration narration, int offset});

int _openListeningPlayers = 0;

/// True while a [SpeechSheet] screen is currently mounted.
bool get isListeningPlayerOpen => _openListeningPlayers > 0;

Future<void> showListeningPlayer(
  BuildContext context, {
  required Book book,
  required LibraryRepository library,
  required List<ChapterInfo> chapters,
  ListeningCatalog? catalog,
  required int index,
  required Chapter original,
  required Chapter displayed,
  Chapter? prepared,
  required String? translated,
  required bool showOriginal,
  required ReadingPreferences settings,
  int? listenFrom,
  bool Function()? canOpen,
  void Function(Narration narration, int offset)? onReadFromHere,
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
  // A chapter can change without replacing the reader route. Keep the
  // opening guard separate from the player's eventual return to reading.
  bool opening() => current() && canOpen?.call() != false;
  if (!opening()) return;
  final fromReader = listenFrom != null;
  if (listenFrom != null) {
    final text = displayed.text;
    if (index < 0 ||
        index >= (catalog?.total ?? chapters.length) ||
        text.length > 2000000 ||
        listenFrom < 0 ||
        listenFrom >= text.length ||
        CharacterRange.at(
              text,
              listenFrom,
              listenFrom + 1,
            ).stringBeforeLength !=
            listenFrom ||
        displayed.title != original.title) {
      notify(context, context.l10n.readingFlowPassageUnavailable);
      return;
    }
  }
  catalog?.pin(index);
  Uint8List? cover;
  if (!private && book.hasCover) {
    try {
      cover = await library.cover(book.id);
    } catch (_) {
      cover = null;
    }
    if (!context.mounted || !opening()) return;
  }
  final sessions = StatisticsScope.of(context);
  final downloads = DownloadScope.maybeOf(context);
  final canFetchRemote =
      book.sourceId != null &&
      downloads != null &&
      identical(downloads.library, library);
  final source = ListeningBook(
    catalog: catalog,
    book: book,
    cover: cover,
    index: index,
    chapters: chapters,
    original: original,
    remember: !private,
    displayed: displayed,
    prepared: prepared,
    translated: translated,
    readTranslatedAloud: fromReader
        ? !showOriginal && displayed.text == translated
        : settings.readTranslatedAloud,
    saved: savedTranslations,
    showOriginal: showOriginal,
    read: (position) => library.read(book.id, position),
    prepare: (text) => applyReadingRules(bookId: book.id, text: text),
    register: (narration, index) =>
        sessions?.register(narration, (bookId: book.id, index: index)),
    fetchChapter: !canFetchRemote
        ? null
        : (target, expected, {required active, required whilePresented}) async {
            await downloads.readNow(
              book.id,
              target,
              active,
              whilePresented: whilePresented,
              missing: SourceIssue.backupMissing,
              expectedSourceId: book.sourceId,
              expectedTitle: expected.title,
              checkedHeading: expected,
            );
            if (!active()) return null;
            return library.headingAt(book.id, target);
          },
  );
  // A bilingual projection or unsaved preview may have no corresponding
  // single narration. Never reuse its offset in a different edition.
  if (fromReader && source.opened.text != displayed.text) {
    notify(context, context.l10n.readingFlowPassageUnavailable);
    return;
  }
  // Only the reader's ordinary Listen action can arm a fresh start. A
  // selection has its own exact-offset flow, and a reconnect owns its cursor.
  final device = speechRepository;
  final revision = security?.artRevision;
  bool fresh() =>
      !kIsWeb &&
      !fromReader &&
      !private &&
      onReadFromHere != null &&
      security != null &&
      !security.sealed &&
      security.artRevision == revision &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      device is LocalSpeechQueue &&
      device.latestSpeech == null &&
      speechSequence.latest == null &&
      speechServers.active == null;
  var arm = fresh();
  void privacyChanged() {
    if (settings.incognito) arm = false;
  }

  final lifecycle = arm
      ? AppLifecycleListener(onStateChange: (_) => arm = false)
      : null;
  if (arm) settings.addListener(privacyChanged);
  SpeechServer? server;
  try {
    await listeningPreferences.load();
    if (!context.mounted || !opening()) return;
    server = speechServers.forBook(book.id);
    if (server == null && speechServersSupported) {
      server = (await audioStudioStore.load()).active?.server;
    }
  } on SynthesisFailure catch (failure) {
    arm = false;
    if (!context.mounted || !opening()) return;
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
    // Allow the reader to observe its route becoming current again.
    if (canOpen != null) await WidgetsBinding.instance.endOfFrame;
  } finally {
    lifecycle?.dispose();
    if (lifecycle != null) settings.removeListener(privacyChanged);
  }
  if (!context.mounted || !opening()) return;
  final autoPlay =
      arm && server == null && listeningPreferences.value.autoPlay && fresh();
  final player = MaterialPageRoute<_ReadPoint>(
    builder: (owner) => SpeechSheet(
      chapter: source.opened,
      listenFrom: listenFrom,
      readerStartAllowed: !autoPlay
          ? null
          : (gate) =>
                context.mounted &&
                route?.isActive == true &&
                identical(gate, security) &&
                gate?.coverSession == generation &&
                gate?.artRevision == revision,
      repository: device,
      sequence: speechSequence,
      voiceManager: voiceRepository,
      serversEnabled: speechServersSupported,
      activeServer: server,
      preferences: listeningPreferences,
      book: source,
      settings: settings,
      loadNextChapter: source.load,
      chapterAvailable: source.available,
      onReadFromHere: onReadFromHere == null
          ? null
          : (narration, offset) =>
                Navigator.of(owner)
                    .pop<_ReadPoint>((narration: narration, offset: offset)),
    ),
  );
  final point = await withReaderHighlightsHidden(
    book.id,
    index,
    !private,
    () => Navigator.push<_ReadPoint>(context, player),
  );
  if (point == null || onReadFromHere == null) return;
  // Wait for the outgoing page to release its display and listening session.
  await player.completed;
  if (!context.mounted ||
      !current() ||
      !identical(SecurityScope.maybeOf(context), security) ||
      WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
    return;
  }
  onReadFromHere(point.narration, point.offset);
}

class SpeechSheet extends StatefulWidget {
  const SpeechSheet({
    super.key,
    required this.chapter,
    required this.repository,
    this.listenFrom,
    this.readerStartAllowed,
    this.loadNextChapter,
    this.chapterAvailable,
    this.sequence,
    this.book,
    this.settings,
    this.voiceManager,
    this.serversEnabled = false,
    this.activeServer,
    this.preferences,
    this.onReadFromHere,
  });
  final Narration chapter;
  final int? listenFrom;
  final bool Function(SecurityController?)? readerStartAllowed;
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
  final void Function(Narration narration, int offset)? onReadFromHere;

  @override
  State<SpeechSheet> createState() => _SpeechSheetState();
}

class _SpeechSheetState extends State<SpeechSheet> with WidgetsBindingObserver {
  bool _visible = false;
  SecurityController? _security;
  (int, int)? _privacy;
  int _session = 0;
  int _selection = 0;
  // The drawer can be disposed between adjustments. Keep only a rate the
  // current player has actually received from this voice, never a slider draft.
  double? _lastRate;
  bool _cancelledStart = false;
  final _cacheRevision = ValueNotifier<int>(0);

  @override
  void didUpdateWidget(SpeechSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.book, oldWidget.book) ||
        !identical(widget.chapter, oldWidget.chapter) ||
        !identical(widget.repository, oldWidget.repository) ||
        !identical(widget.settings, oldWidget.settings) ||
        !identical(widget.activeServer, oldWidget.activeServer)) {
      _session++;
      _selection++;
      _forgetFind();
      _lastRate = null;
      _cancelledStart = true;
      _cacheRevision.value++;
    }
  }

  int _revealRequest = 0;
  bool _seeking = false;
  bool _awaitingCursor = false;
  TextRange? _findRange;
  _SpokenFindMemory? _lastFind;
  bool _finding = false;
  int _resumeRequest = 0;
  late bool _private = _settings.incognito;
  late final _display = DisplayRequest(
    onUnavailable: () {
      if (mounted && _visible && _security?.sealed != true && !_leaving) {
        notify(context, context.l10n.readerWakeDenied);
      }
    },
  );

  void _syncWake() {
    if (_settings.incognito != _private) {
      _forgetFind();
      _lastRate = null;
      _cancelledStart = true;
      _private = _settings.incognito;
      _finishStartWait();
      _session++;
      _cacheRevision.value++;
      _olderFor = null;
      _restored = null;
    }
    if (!_canQueueLocal()) _controls.revokeLocal();
    final repo = widget.repository;
    if (repo is SpeechUiLifecycle) repo.setUiActive(_present);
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
    if (_privacy != session || owner?.sealed == true) {
      if (owner?.sealed == true) _finishStartWait();
      _forgetFind();
      _lastRate = null;
      if (_privacy != null || owner?.sealed == true) _cancelledStart = true;
      _session++;
      _cacheRevision.value++;
      _olderFor = null;
      _restored = null;
      _controls.revokeLocal();
    }
    _privacy = session;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    if (!identical(owner, _security)) {
      _forgetFind();
      _lastRate = null;
      _cacheRevision.value++;
      _controls.revokeLocal();
      _security?.removeListener(_privacyChanged);
      _security = owner;
      _security?.addListener(_privacyChanged);
      _privacyChanged();
    }
    _visible = ModalRoute.isCurrentOf(context) ?? true;
    if (!_visible) _cancelledStart = true;
    _syncWake();
    if (_present) _followConfirmedChapter();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      _forgetFind();
      _lastRate = null;
      _cancelledStart = true;
      _session++;
      _cacheRevision.value++;
      _olderFor = null;
      _controls.revokeLocal();
    } else if (state == AppLifecycleState.resumed && mounted && !_leaving) {
      // Reconcile the most recent background event once, without replaying
      // every word callback received while the route was covered.
      _followConfirmedChapter();
      setState(() {});
    }
    _syncWake();
  }

  final _scaffold = GlobalKey<ScaffoldState>();
  late final _settings = widget.settings ?? ReadingPreferences(null);
  late final _paper = ReadingPreferences.preview(_settings);
  ListeningStyle? _paperStyle;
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
  TextWindows? _follow, _windows;
  ({int cursor, int? end, bool sentence})? _lastHighlight;
  final _position = ValueNotifier<int>(0);
  final _marker =
      ValueNotifier<({SpokenRange? focus, int window, bool inMatch})?>(null);
  bool _fullscreen = false;
  bool _paged = false;
  final _pageJumps = ValueNotifier<int>(0);
  bool _leaving = false;
  String Function(AppStrings)? _failure;
  bool _translationMissing = false;
  bool _busy = false;
  int? _jumpTarget;
  int _jumpRevision = 0;
  ({String? title, bool Function() current, VoidCallback? retry})? _failedJump;
  String? _olderFor;
  late SpeechServer? _server = widget.activeServer;
  late final StreamSubscription<void> _updates;
  late final StreamSubscription<SpeechState> _speech;
  bool _streamFailed = false;
  // Back can arrive after a playback event but before the next frame.
  SpeechState? _latest;

  // The shared device feed publishes its snapshot before delivering it to
  // route subscribers. A queue snapshot alone misses single-chapter sessions.
  SpeechState? get _reportedSpeech {
    final device = widget.repository;
    return device is LocalSpeechQueue
        ? device.latestSpeech ?? _latest
        : _latest;
  }

  bool _samePlaybackReport(SpeechState shown) {
    final live = _reportedSpeech;
    return live != null &&
        live.chapterId == shown.chapterId &&
        live.phase == shown.phase &&
        live.resumeOnFocus == shown.resumeOnFocus &&
        live.engine == shown.engine &&
        live.voice == shown.voice &&
        live.online == shown.online;
  }

  late bool _fromReader = widget.listenFrom != null;
  Completer<bool>? _startingPoint;
  _ReadPoint? _restored;
  Completer<void>? _pausePending;

  bool get _present =>
      mounted &&
      !_leaving &&
      _visible &&
      _security?.sealed != true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  // A queue that outlived its original route owns a separate catalog. Load
  // neighbours only when that queue actually confirms a different chapter.
  void _followConfirmedChapter() {
    final book = widget.book;
    if (_fromReader ||
        !_present ||
        book == null ||
        book.catalog.window == null) {
      return;
    }
    final id = _latest?.chapterId;
    final spoken = _controls.sequence.playing(id);
    final at = spoken?.chapterIndex;
    if (spoken == null ||
        at == null ||
        spoken.bookId != book.book.id ||
        spoken.remember != book.remember ||
        spoken.translated != book.isTranslated ||
        at < 0 ||
        at >= book.chapterCount) {
      return;
    }
    if (book.heading(at) != null &&
        (at == 0 || book.heading(at - 1) != null) &&
        (at + 1 == book.chapterCount || book.heading(at + 1) != null)) {
      return;
    }
    final permitted = _permission();
    bool current() =>
        _present &&
        permitted() &&
        identical(widget.book, book) &&
        _latest?.chapterId == id &&
        _controls.sequence.playing(id)?.id == spoken.id &&
        spoken.translated == book.isTranslated;
    unawaited(() async {
      try {
        final row = await book.catalog.around(at, current: current);
        if (!current() || row == null || !row.available) return;
        setState(() {
          _controls.update(_latest!);
          if (_controls.selected.chapterIndex == at) book.catalog.pin(at);
        });
      } catch (_) {
        // Never interrupt the confirmed native audio or retry on word events.
        if (mounted && current()) notify(context, context.l10n.catalogChanged);
      }
    }());
  }

  void _onSpeech(SpeechState state) {
    if (!mounted || _leaving) return;
    final previous = _latest;
    final afterSeek = _awaitingCursor;
    _awaitingCursor = false;
    final selected = _controls.selected;
    if (previous?.engine != state.engine ||
        previous?.voice != state.voice ||
        previous?.online != state.online) {
      _lastRate = null;
    }
    if (state.rate != 1 &&
        state.rate != _lastRate &&
        _present &&
        state.rate >= .5 &&
        state.rate <= 2 &&
        state.error == null &&
        state.phase != SpeechPhase.failed) {
      _lastRate = state.rate;
    }
    _latest = state;
    final refresh =
        afterSeek ||
        _streamFailed ||
        previous == null ||
        !_sameTransport(previous, state);
    // Keep consuming transport changes and acknowledgements, but avoid
    // resolving the queue and chapter identity for each hidden word. The
    // next visible build applies the newest cursor before drawing the text.
    if (!_present && !refresh && !_busy && !_fromReader) return;
    if (_fromReader) {
      // The service can replay a paused chapter or an advanced queue on
      // subscription. Neither owns the reader's pending selection.
      final starting = _startingPoint;
      if (starting != null && !starting.isCompleted) {
        if (state.phase == SpeechPhase.failed) {
          starting.complete(false);
        } else if (state.chapterId == widget.chapter.id &&
            state.playWhenReady) {
          // A previous session can still emit this same chapter while its
          // queue drains. Only accept the selected passage as the start.
          final range = _controls.passages.atOrNear(widget.listenFrom!);
          final at = state.offset;
          if (range != null &&
              at != null &&
              at >= range.start &&
              at < range.end) {
            starting.complete(true);
          }
        }
      }
      if (previous == null &&
          !kIsWeb &&
          !_settings.incognito &&
          _server == null &&
          !state.online &&
          state.phase == SpeechPhase.idle) {
        final permitted = _permission();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (permitted() &&
              _present &&
              !_busy &&
              _fromReader &&
              identical(_latest, state) &&
              !_streamFailed) {
            unawaited(_run(_playPoint));
          }
        });
      }
    } else {
      _controls.update(state);
    }
    if (!state.playWhenReady || previous?.chapterId != state.chapterId) {
      _finishPauseWait();
    }
    final changed =
        !identical(selected, _controls.selected) ||
        previous?.chapterId != state.chapterId;
    if (changed ||
        !state.hasPosition ||
        state.playWhenReady ||
        state.phase == SpeechPhase.paused) {
      _restored = null;
    }
    if (changed) {
      _followConfirmedChapter();
      _selection++;
      if (!identical(selected, _controls.selected) ||
          state.chapterId != null && state.chapterId != _controls.selected.id) {
        _forgetFind();
      }
    }
    if (changed || previous?.phase != state.phase) _cacheRevision.value++;
    if (previous == null &&
        !_fromReader &&
        !_streamFailed &&
        widget.readerStartAllowed != null) {
      _tryReaderStart(state);
    }
    if (changed || previous?.hasPosition != state.hasPosition) {
      _olderFor = null;
      _resumeRequest++;
    }
    _streamFailed = false;
    if (!_present) return;
    if (refresh || changed) {
      setState(() {});
    } else if (_controls.active) {
      _updateProgress(state);
    }
  }

  void _tryReaderStart(SpeechState initial) {
    final device = widget.repository;
    final positions = switch (widget.repository) {
      BookListeningPositions store => store,
      _ => null,
    };
    // SpeechFeed emits a synthetic empty state when its channel closes.
    // Only the first live, unoccupied device snapshot can authorize Play.
    if (!_present ||
        _cancelledStart ||
        device is! LocalSpeechQueue ||
        identical(initial, const SpeechState()) ||
        initial.phase != SpeechPhase.idle ||
        initial.chapterId != null ||
        initial.title.isNotEmpty ||
        initial.online ||
        positions == null ||
        initial.progress != 0 ||
        (initial.offset ?? 0) != 0 ||
        initial.sleepDeadline != null ||
        initial.error != null ||
        initial.serverIssue != null) {
      return;
    }
    final chapter = widget.chapter;
    final permitted = _permission();
    final revision = _cacheRevision.value;
    var dispatched = false;
    bool allowed() {
      if (!permitted() ||
          !_present ||
          _cancelledStart ||
          _streamFailed ||
          widget.readerStartAllowed?.call(_security) != true ||
          widget.preferences?.value.autoPlay != true ||
          !_canQueueLocal() ||
          speechServers.active != null ||
          chapter.server != null ||
          !chapter.scoped ||
          !identical(chapter, _controls.selected) ||
          _controls.offset != 0 ||
          ModalRoute.isCurrentOf(context) != true) {
        return false;
      }
      final live = device.latestSpeech;
      // The native acknowledgement may precede the command result. Keep
      // the normal auto-next binding only for this same local narration.
      return identical(live, initial) ||
          (dispatched &&
              live != null &&
              !live.online &&
              live.playWhenReady &&
              live.chapterId == chapter.id);
    }

    bool fresh() =>
        allowed() &&
        !_busy &&
        revision == _cacheRevision.value &&
        identical(_latest, initial) &&
        identical(device.latestSpeech, initial) &&
        _controls.sequence.latest == null &&
        _controls.action == SpeechAction.start;

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!fresh() || chapter.text.length > 2000000) return;
      // A global bookmark flag would block unrelated books. Ask the native
      // owner with this book's opaque scope, never the passage or raw title.
      if (await positions.hasBookPosition(chapter) || !mounted || !fresh()) {
        return;
      }
      if (_controls.passages.first == null) return;
      unawaited(
        _run(
          () => _controls.toggle(
            permitted: allowed,
            onStartDispatch: () => dispatched = true,
          ),
        ),
      );
    });
  }

  // Chrome, drawers and voice controls do not depend on word timings.
  // Compare just the displayed voice label, even when a platform emits a
  // fresh catalog map with each playback event.
  bool _sameTransport(SpeechState a, SpeechState b) =>
      a.chapterId == b.chapterId &&
      (widget.onReadFromHere == null ||
          _validOffset(_controls.selected, a.offset) ==
              _validOffset(_controls.selected, b.offset)) &&
      a.phase == b.phase &&
      a.resumeOnFocus == b.resumeOnFocus &&
      a.canPrevious == b.canPrevious &&
      a.canNext == b.canNext &&
      a.hasPosition == b.hasPosition &&
      sameSleepTimer(a, b) &&
      a.title == b.title &&
      a.engine == b.engine &&
      a.voice == b.voice &&
      a.online == b.online &&
      a.voices[a.voice] == b.voices[b.voice] &&
      a.rate == b.rate &&
      a.pitch == b.pitch &&
      a.error == b.error &&
      a.serverIssue == b.serverIssue;

  void _updateProgress(SpeechState state) {
    final passages = _controls.passages;
    final cursor = (_fromReader ? widget.listenFrom! : _controls.cursor).clamp(
      0,
      passages.text.length,
    );
    if (!identical(_follow?.text, passages.text)) {
      _follow = TextWindows(passages.text, step: 256);
      _windows = TextWindows(passages.text);
      _lastHighlight = null;
    }
    final end = _controls.active && state.offset == cursor
        ? state.mergedEnd
        : null;
    final sentence = widget.preferences?.value.sentences == true;
    final request = (cursor: cursor, end: end, sentence: sentence);
    if (_lastHighlight == request) return;
    _lastHighlight = request;
    final target = passages.highlightAt(cursor, end, sentence: sentence);
    final focus = _follow!.focus(cursor, target);
    _position.value = cursor;
    // A Find hit may occupy only a few words of an otherwise unchanged
    // paragraph. Wake the transcript at its boundaries, not on each word.
    final match = _findRange;
    _marker.value = (
      focus: focus,
      window: _windows!.indexOf(cursor),
      inMatch: match != null && cursor >= match.start && cursor < match.end,
    );
  }

  @override
  void initState() {
    super.initState();
    _openListeningPlayers++;
    // A native session may have appeared while the new route was mounting.
    final device = widget.repository;
    _cancelledStart =
        widget.readerStartAllowed == null ||
        device is! LocalSpeechQueue ||
        device.latestSpeech != null ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed;
    _fullscreen = widget.preferences?.value.immersive ?? false;
    WidgetsBinding.instance.addObserver(this);
    _settings.addListener(_syncWake);
    _settings.addListener(_syncPaper);
    readingRulesChanged.addListener(_rulesChanged);
    _preferenceChanges = widget.preferences?.changes.listen((options) {
      if (!mounted || _leaving) return;
      if (!options.autoNext) _controls.revokeLocal();
      if (identical(options.style, _paperStyle)) {
        // A sleep, queue or highlighting preference does not change font
        // metrics. Keep every mounted text window's reading scope intact.
        setState(() {});
      } else {
        _syncPaper();
      }
    });
    _syncPaper();
    _updates = _controls.sequence.updates.listen((_) {
      if (_present) setState(() {});
    });
    if (!_fromReader) _latest = _reportedSpeech ?? _controls.sequence.latest;
    _speech = widget.repository.changes.listen(
      _onSpeech,
      onError: (Object _) {
        _finishStartWait();
        _finishPauseWait();
        if (mounted && !_leaving) {
          _cacheRevision.value++;
          setState(() => _streamFailed = true);
        }
      },
    );
  }

  @override
  void dispose() {
    if (_openListeningPlayers > 0) _openListeningPlayers--;
    _leaving = true;
    final repo = widget.repository;
    if (repo is SpeechUiLifecycle) repo.setUiActive(false);
    _forgetFind();
    _cacheRevision.value++;
    _cacheRevision.dispose();
    _finishStartWait();
    _finishPauseWait();
    WidgetsBinding.instance.removeObserver(this);
    _security?.removeListener(_privacyChanged);
    _settings.removeListener(_syncWake);
    readingRulesChanged.removeListener(_rulesChanged);
    _display.update(false);
    _controls.detach();
    unawaited(_speech.cancel());
    unawaited(_updates.cancel());
    unawaited(_preferenceChanges?.cancel());
    _position.dispose();
    _pageJumps.dispose();
    _marker.dispose();
    _settings.removeListener(_syncPaper);
    _paper.dispose();
    if (widget.settings == null) _settings.dispose();
    super.dispose();
  }

  // Reuse the reader's text layout and style controls with playback-local
  // size, alignment and palette. Changes here never overwrite reading paper.
  void _syncPaper() {
    final style = (widget.preferences?.value ?? const ListeningOptions()).style;
    _paperStyle = style;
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
    final session = _session;
    return () =>
        mounted &&
        !_leaving &&
        _session == session &&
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
    final selection = _selection;
    final permitted = _permission();
    bool same() =>
        permitted() &&
        selection == _selection &&
        offset == _controls.offset &&
        identical(chapter, _controls.selected);
    if (!same()) return;
    if (rules || request) _controls.revokeLocal();
    String? added;
    if (request) {
      final raw = await source.raw(offset);
      if (!mounted || !same() || ModalRoute.isCurrentOf(context) != true) {
        return;
      }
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
    if (!request &&
        !rules &&
        permitted() &&
        _controls.offset == offset &&
        _controls.translated == translated) {
      try {
        await _settings.update(readTranslatedAloud: translated);
      } catch (_) {
        throw const ListeningSaveFailure();
      }
    }
  }

  void _rulesChanged() {
    _cancelledStart = true;
    _controls.revokeLocal();
    if (!mounted || _leaving || (_failedJump == null && _jumpTarget == null)) {
      return;
    }
    ++_jumpRevision;
    setState(() {
      _jumpTarget = null;
      _failedJump = null;
      _failure = null;
    });
  }

  // Only an idle local read can be superseded. The platform owns an active
  // compare-and-switch until it reports the accepted chapter.
  bool get _retarget => _jumpTarget != null && !_controls.active;

  bool _canFetchJump(int target) =>
      target != _controls.offset &&
      widget.loadNextChapter != null &&
      widget.book?.needsFetch(target) == true;

  bool _canSelect(int target) =>
      _latest != null &&
      !_streamFailed &&
      (!_busy || _retarget) &&
      (_controls.canJump(target) ||
          _canFetchJump(target) ||
          (_retarget && target == _controls.offset));

  void _selectChapter(int target, {String? rejoinId}) {
    if (!_present || !_canSelect(target) || target == _jumpTarget) return;
    final permitted = _permission();
    if (!permitted()) return;
    final route = ModalRoute.of(context);
    final initial = ++_jumpRevision;
    if (_retarget) {
      setState(() => _jumpTarget = target);
      return;
    }
    _jumpTarget = target;
    unawaited(
      _run(() async {
        try {
          while (permitted()) {
            final next = _jumpTarget;
            if (next == null || next == _controls.offset) return;
            final request = _jumpRevision;
            final join = request == initial ? rejoinId : null;
            final anchor = _controls.selected;
            final version = _cacheRevision.value;
            final translated = _controls.translated;
            final before = _latest!;
            final server = _server;
            final book = widget.book;
            final index = (book?.index ?? 0) + next;
            final title = book?.heading(index)?.title;
            bool current() =>
                permitted() &&
                request == _jumpRevision &&
                (join == null ||
                    (_latest?.chapterId == join &&
                        _controls.sequence.playing(join) != null));
            // A word callback can advance the cursor. A new session, voice,
            // pause state or text variant invalidates this exact destination.
            bool unchanged() =>
                current() &&
                !_streamFailed &&
                _samePlaybackReport(before) &&
                version == _cacheRevision.value &&
                identical(anchor, _controls.selected) &&
                identical(server, _server) &&
                _controls.translated == translated &&
                _latest?.chapterId == before.chapterId &&
                _latest?.resumeOnFocus == before.resumeOnFocus &&
                _latest?.engine == before.engine &&
                _latest?.voice == before.voice &&
                _latest?.online == before.online &&
                (book == null ||
                    title != null && book.heading(index)?.title == title);
            bool authorized() =>
                !_controls.active ||
                server == null ||
                server.offline ||
                book != null &&
                    identical(speechServers.forBook(book.book.id), server);
            bool fetchPresented() =>
                unchanged() && authorized() && route?.isActive != false;
            bool fetchActive() =>
                fetchPresented() &&
                route?.isCurrent != false &&
                WidgetsBinding.instance.lifecycleState ==
                    AppLifecycleState.resumed;
            // Check again after local loading, before the existing guarded
            // switch. Once accepted, let the new chapter bind its own queue.
            bool allowed() => identical(anchor, _controls.selected)
                ? (_present || fetchActive()) && unchanged() && authorized()
                : current();
            try {
              if (book != null && book.needsFetch(next)) {
                final ready = await book.ensureAvailable(
                  next,
                  active: fetchActive,
                  whilePresented: fetchPresented,
                );
                if (!ready) {
                  if (fetchActive()) throw PlaybackFailure.unavailable;
                  if (request == _jumpRevision || _controls.active) return;
                  continue;
                }
              }
              await _controls.jump(next, permitted: allowed);
            } catch (error) {
              if (error is SourceFailure &&
                  error.issue == SourceIssue.cancelled) {
                if (request == _jumpRevision || _controls.active) return;
                continue;
              }
              if (unchanged()) {
                final retryable =
                    error != PlaybackFailure.stale &&
                    error is! MissingPluginException &&
                    error is! ArgumentError &&
                    error is! SynthesisFailure &&
                    error is! ListeningSaveFailure &&
                    (error is! SourceFailure || error.issue.canRetry) &&
                    (_controls.canJump(next) || _canFetchJump(next)) &&
                    authorized();
                _failedJump = (
                  title: title,
                  current: unchanged,
                  retry: !retryable
                      ? null
                      : () {
                          if (_busy ||
                              !_present ||
                              !unchanged() ||
                              !authorized() ||
                              !_canSelect(next)) {
                            return;
                          }
                          _selectChapter(next, rejoinId: join);
                        },
                );
                rethrow;
              }
            }
            if (request == _jumpRevision || _controls.active) return;
          }
        } finally {
          _jumpTarget = null;
          _olderFor = null;
        }
      }),
    );
  }

  Future<void> _toggle() async {
    final target = _server;
    final permitted = _permission();
    final chapter = _controls.selected;
    final before = _latest;
    final revision = _cacheRevision.value;
    if (before == null || !permitted()) return;
    if (_controls.action != SpeechAction.start) {
      await _controls.toggle(server: target, permitted: permitted);
      return;
    }
    bool current() =>
        permitted() &&
        !_streamFailed &&
        ModalRoute.of(context)?.isCurrent != false &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        identical(chapter, _controls.selected) &&
        identical(target, _server);
    bool unchanged() =>
        current() &&
        _samePlaybackReport(before) &&
        revision == _cacheRevision.value &&
        _controls.action == SpeechAction.start &&
        _latest?.chapterId == before.chapterId &&
        _latest?.engine == before.engine &&
        _latest?.voice == before.voice &&
        _latest?.online == before.online &&
        _latest?.resumeOnFocus == before.resumeOnFocus;
    if (target != null &&
        !target.offline &&
        !await confirmSynthesis(context, target)) {
      return;
    }
    if (!unchanged()) return;
    // Disabling an old queue may yield to a pause or another player. After
    // Play, allow this chapter's own acknowledgement to bind auto-next.
    var dispatched = false;
    bool acknowledged() {
      if (!dispatched || !current()) return false;
      final live = _reportedSpeech;
      return _latest?.chapterId == chapter.id &&
          _latest?.playWhenReady == true &&
          live?.chapterId == chapter.id &&
          live?.playWhenReady == true;
    }

    await _controls.toggle(
      server: target,
      onStartDispatch: () => dispatched = true,
      permitted: () => unchanged() || acknowledged(),
    );
  }

  void _finishStartWait() {
    final pending = _startingPoint;
    _startingPoint = null;
    if (pending != null && !pending.isCompleted) pending.complete(false);
  }

  Future<void> _playPoint() async {
    final before = _latest;
    final offset = widget.listenFrom;
    final chapter = widget.chapter;
    final target = _server;
    final permitted = _permission();
    if (!_fromReader ||
        !_present ||
        before == null ||
        _streamFailed ||
        offset == null ||
        !_validOffset(chapter, offset) ||
        !permitted()) {
      return;
    }
    if (_controls.passages.first == null) throw ArgumentError('Empty chapter');
    final book = widget.book;
    if (book != null &&
        (chapter.bookId != book.book.id ||
            chapter.chapterIndex != book.index ||
            chapter.remember != book.remember ||
            chapter.translated != book.isTranslated)) {
      throw PlaybackFailure.stale;
    }
    if (target != null && !target.offline) {
      if (!await confirmSynthesis(context, target)) return;
    } else if (target == null && before.online) {
      final labels = context.l10n;
      final approved = await confirmReaderAction(
        context,
        labels.voiceConsent,
        labels.voiceConsentDetail(
          before.engine.trim().isEmpty ? labels.systemDefault : before.engine,
        ),
        action: labels.play,
      );
      if (!approved) return;
    }
    bool allowed() =>
        permitted() &&
        !_streamFailed &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(_server, target) &&
        identical(chapter, _controls.selected) &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    bool unchanged() =>
        _samePlaybackReport(before) &&
        _latest?.chapterId == before.chapterId &&
        _latest?.phase == before.phase &&
        _latest?.voice == before.voice &&
        _latest?.engine == before.engine &&
        _latest?.online == before.online;
    if (!allowed() || !unchanged()) throw PlaybackFailure.stale;

    // This route's controls are still idle. Stage the exact offset locally
    // so the single start command supersedes resume without a live seek.
    await _controls.seek(offset);
    if (!allowed() || !unchanged()) throw PlaybackFailure.stale;
    final started = Completer<bool>();
    // Losing foreground revokes commands. A dispatched Play can still be
    // acknowledged by a switch from another chapter to the chosen passage.
    final owner = widget;
    final security = _security;
    final revision = security?.artRevision;
    bool observing() =>
        mounted &&
        !_leaving &&
        !_streamFailed &&
        identical(_startingPoint, started) &&
        identical(widget, owner) &&
        identical(_security, security) &&
        security?.sealed != true &&
        security?.artRevision == revision &&
        identical(_server, target) &&
        identical(_controls.selected, chapter) &&
        before.chapterId != chapter.id;
    try {
      await _controls.toggle(
        server: target,
        // Clearing the previous queue can yield or cancel before Play.
        onStartDispatch: () => _startingPoint = started,
        permitted: () =>
            allowed() &&
            (started.isCompleted
                ? identical(_startingPoint, started)
                : unchanged()),
      );
      if (!identical(_startingPoint, started)) {
        if (allowed()) throw PlaybackFailure.stale;
        return;
      }
      if (!allowed() && !observing()) return;
      final accepted = await started.future.timeout(
        const Duration(seconds: 4),
        onTimeout: () => false,
      );
      if (!allowed()) {
        if (!observing() || !accepted) return;
        final live = _reportedSpeech;
        if (live == null ||
            live.chapterId != chapter.id ||
            live.actionFor(chapter) == SpeechAction.start ||
            !_samePlaybackReport(_latest!)) {
          return;
        }
      }
      if (_latest?.phase == SpeechPhase.failed) return;
      bool owns(String? id) =>
          id == chapter.id || _controls.sequence.owns(chapter.id, id);
      final shown = _latest?.chapterId;
      final live = _reportedSpeech?.chapterId;
      if (!accepted || !owns(shown) || (live != shown && !owns(live))) {
        throw PlaybackFailure.stale;
      }
      _fromReader = false;
      _controls.update(_latest!);
      _revealRequest++;
    } finally {
      if (identical(_startingPoint, started)) _finishStartWait();
    }
  }

  bool _validOffset(Narration narration, int? offset) {
    if (offset == null || offset < 0 || offset >= narration.text.length) {
      return false;
    }
    // A UTF-16 position must not split a surrogate pair.
    final unit = narration.text.codeUnitAt(offset);
    return unit < 0xdc00 || unit > 0xdfff;
  }

  void _forgetFind() {
    _lastFind?.clear();
    _lastFind = null;
    _findRange = null;
  }

  bool get _canFind =>
      !_fromReader &&
      !_busy &&
      !_streamFailed &&
      _latest != null &&
      _controls.passages.first != null &&
      (_latest!.phase == SpeechPhase.idle ||
          _controls.active && _latest!.chapterId == _controls.selected.id);

  Future<void> _findSpoken() async {
    final scaffold = _scaffold.currentState;
    if (_finding ||
        !_present ||
        !_canFind ||
        scaffold?.isDrawerOpen == true ||
        scaffold?.isEndDrawerOpen == true ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final permitted = _permission();
    final narration = _controls.selected;
    final selection = _selection;
    final offset = _controls.offset;
    final book = widget.book;
    final active = _controls.active;
    final repository = widget.repository;
    final opened = widget.chapter;
    final settings = widget.settings;
    final server = _server;
    final memory = _lastFind ??= _SpokenFindMemory();
    // The modal covers the player. Keep its ownership checks independent
    // of playhead updates and recheck after the result route pops.
    bool current() =>
        permitted() &&
        identical(memory, _lastFind) &&
        _canFind &&
        selection == _selection &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        identical(opened, widget.chapter) &&
        identical(settings, widget.settings) &&
        identical(repository, widget.repository) &&
        identical(server, _server) &&
        identical(book, widget.book) &&
        identical(narration, _controls.selected) &&
        active == _controls.active &&
        offset == _controls.offset &&
        (book == null ||
            narration.bookId == book.book.id &&
                narration.chapterIndex == book.index + offset &&
                narration.remember == book.remember &&
                narration.translated == book.isTranslated);
    if (!current()) return;
    _finding = true;
    try {
      final hit = await sheet<TextHit>(
        context,
        ListenableBuilder(
          listenable: _cacheRevision,
          builder: (context, _) => current()
              ? _SpokenFind(narration.text, current, memory)
              : ListTile(
                  title: Text(context.l10n.speechMoved),
                  trailing: const CloseButton(),
                ),
        ),
      );
      if (!mounted ||
          hit == null ||
          !current() ||
          ModalRoute.of(context)?.isCurrent != true ||
          hit.index != 0 ||
          !_validOffset(narration, hit.start) ||
          hit.end <= hit.start ||
          hit.end != narration.text.length &&
              !_validOffset(narration, hit.end)) {
        return;
      }
      await _movePassage(
        () => _controls.seek(hit.start),
        match: TextRange(start: hit.start, end: hit.end),
      );
    } finally {
      _finding = false;
    }
  }

  // Don't rejoin the old highlight while a paragraph command is in flight.
  // Only an accepted move on this narration can end manual browsing.
  Future<void> _movePassage(Future<void> Function() move, {TextRange? match}) {
    final permitted = _permission();
    final selection = _selection;
    final narration = _controls.selected;
    final active = _controls.active;
    bool current() =>
        permitted() &&
        !_streamFailed &&
        !_fromReader &&
        selection == _selection &&
        identical(narration, _controls.selected) &&
        active == _controls.active &&
        ModalRoute.of(context)?.isCurrent != false &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    return _run(() async {
      if (!current()) return;
      final before = _latest;
      _seeking = true;
      try {
        await move();
        if (!current()) return;
        // A successful platform command can precede its position event.
        // Never hand the pre-seek offset back to the reader in that gap.
        _awaitingCursor = active && identical(before, _latest);
        _restored = null;
        _findRange = match;
        _lastHighlight = null;
        _revealRequest++;
      } finally {
        _seeking = false;
      }
    });
  }

  _ReadPoint? _readPoint() {
    final book = widget.book;
    final state = _latest;
    if (widget.onReadFromHere == null ||
        book == null ||
        state == null ||
        _awaitingCursor ||
        _streamFailed ||
        !_present ||
        book.remember == _settings.incognito) {
      return null;
    }
    final narration = _controls.selected;
    final index = book.index + _controls.offset;
    if (narration.bookId != book.book.id ||
        narration.chapterIndex != index ||
        index < 0 ||
        index >= book.chapterCount ||
        narration.remember != book.remember ||
        narration.translated != book.isTranslated) {
      return null;
    }
    // Never use the progress-derived highlight or the default idle cursor.
    if (_controls.active) {
      final offset = state.offset;
      if (state.chapterId != narration.id || !_validOffset(narration, offset)) {
        return null;
      }
      return (narration: narration, offset: offset!);
    }
    final restored = _restored;
    if (restored == null ||
        !state.hasPosition ||
        !narration.scoped ||
        state.playWhenReady ||
        state.phase == SpeechPhase.paused ||
        !identical(restored.narration, narration) ||
        restored.offset != _controls.cursor) {
      return null;
    }
    return restored;
  }

  void _finishPauseWait() {
    final pending = _pausePending;
    if (pending != null && !pending.isCompleted) pending.complete();
  }

  Future<void> _readFromHere() async {
    final permitted = _permission();
    if (!permitted() || ModalRoute.isCurrentOf(context) != true) return;
    final point = _readPoint();
    final submit = widget.onReadFromHere;
    if (point == null || submit == null) return;
    final selection = _selection;
    if (_latest!.playWhenReady) {
      // Method completion and the paused playback event can arrive in either
      // order. Use the existing subscription, keeping the tap-time offset.
      final pending = _pausePending = Completer<void>();
      try {
        await Future.wait<void>([
          widget.repository.command(SpeechAction.pause),
          pending.future,
        ], eagerError: true).timeout(const Duration(seconds: 4));
      } on TimeoutException {
        throw PlaybackFailure.stale;
      } finally {
        _finishPauseWait();
        _pausePending = null;
      }
    }
    if (!mounted ||
        !permitted() ||
        !_present ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (selection != _selection ||
        _streamFailed ||
        !_samePlaybackReport(_latest!) ||
        _latest!.playWhenReady ||
        !identical(_controls.selected, point.narration) ||
        (_controls.active
            ? _latest?.phase != SpeechPhase.paused
            : _restored != point)) {
      throw PlaybackFailure.stale;
    }
    submit(point.narration, point.offset);
  }

  Future<void> _run(Future<void> Function() command) async {
    if (_busy || !mounted || _leaving) return;
    final session = _session;
    final before = _controls.selected;
    final translated = _controls.translated;
    setState(() {
      _busy = true;
      _cacheRevision.value++;
      _failure = null;
      _failedJump = null;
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
      _translationMissing = _failedJump == null;
      _failure = (labels) => labels.speechTranslationUnavailable;
    } on ListeningSaveFailure {
      _failure = (labels) => labels.speechPreference;
    } on SynthesisFailure catch (error) {
      _failure = error.issue.message;
    } on SourceFailure catch (error) {
      if (error.issue != SourceIssue.cancelled) {
        _failure = error.issue.label;
      }
    } on PlatformException {
      _failure = (labels) => labels.speechUnavailable;
    } on ArgumentError {
      _failure = (labels) => labels.speechEmptyChapter;
    } on MissingPluginException {
      _failure = (labels) => labels.speechUnsupported;
    } catch (_) {
      _failure = (labels) => labels.speechLoadFailed;
    } finally {
      if (mounted && !_leaving) {
        setState(() {
          // Idle chapter jumps and text changes need not emit a speech event.
          if (!identical(before, _controls.selected) ||
              translated != _controls.translated) {
            _forgetFind();
          }
          _busy = false;
          if (session != _session) {
            _failure = null;
            _failedJump = null;
            _translationMissing = false;
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => ReadingScope(
    preferences: _paper,
    child: ListenableBuilder(
      listenable: _paper,
      builder: (context, _) => _player(context),
    ),
  );

  Widget _player(BuildContext context) {
    final theme = Theme.of(context);
    final labels = context.l10n;
    final prefs = widget.preferences;
    final options = prefs?.value ?? const ListeningOptions();
    final book = widget.book;
    final state = _latest ?? const SpeechState();
    if (!_fromReader) {
      final before = _controls.selected;
      _controls.update(state);
      if (!identical(before, _controls.selected)) _forgetFind();
    }
    final continued = _controls.continued;
    final active = _controls.active;
    final action = _controls.action;
    final playing = action == SpeechAction.pause;
    final awaiting = _latest == null || _streamFailed || _busy;
    final passages = _controls.passages;
    final selected = _controls.selected;
    final chapterId = selected.id;
    final permitted = _permission();
    final voiceManager = widget.voiceManager;
    final device = widget.repository;
    final voicePrivacy = _settings.incognito;
    final cacheRevision = _cacheRevision.value;
    final cacheServer = _server;
    final cacheOffset = _controls.offset;
    final targetRate = state.rate == 1 ? _lastRate : 1.0;
    // The cache route intentionally covers the player. Keep checking its
    // anchor and editability even while playback UI updates are suspended.
    bool cacheCurrent() =>
        permitted() &&
        _cacheRevision.value == cacheRevision &&
        !_busy &&
        !_streamFailed &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        (_latest?.phase == SpeechPhase.idle ||
            _latest?.phase == SpeechPhase.failed) &&
        identical(widget.book, book) &&
        identical(_server, cacheServer) &&
        identical(_controls.selected, selected) &&
        _controls.offset == cacheOffset &&
        (book == null ||
            (selected.bookId == book.book.id &&
                selected.chapterIndex == book.index + cacheOffset &&
                selected.remember == book.remember &&
                selected.translated == book.isTranslated));
    _updateProgress(state);
    if (_failedJump?.current() == false) {
      _failure = null;
      _failedJump = null;
    }
    final failedJump = _failedJump;
    final issue =
        _failure?.call(labels) ??
        (_server?.offline == true && state.phase == SpeechPhase.failed
            ? labels.listeningMissing
            : state.serverIssue?.message(labels)) ??
        (state.error == 'speech.voice'
            ? labels.voiceChooseFailed
            : _streamFailed ||
                  state.error != null ||
                  state.phase == SpeechPhase.failed
            ? _server == null
                  ? labels.speechUnsupported
                  : labels.speechUnavailable
            : null);
    final other =
        !active && (state.playWhenReady || state.phase == SpeechPhase.paused);
    // A reader opened elsewhere in this book can rejoin a confirmed
    // narration without issuing Play or replacing a paused session.
    final spoken = other && !_fromReader
        ? _controls.sequence.playing(state.chapterId)
        : null;
    final spokenIndex = spoken?.chapterIndex;
    final rejoin =
        book != null &&
            spoken != null &&
            spokenIndex != null &&
            spoken.bookId == book.book.id &&
            spoken.remember == book.remember &&
            spoken.translated == _controls.translated &&
            _controls.canJump(spokenIndex - book.index)
        ? spokenIndex - book.index
        : null;
    final label = switch (action) {
      SpeechAction.pause => labels.pause,
      SpeechAction.resume => labels.resume,
      _ => labels.play,
    };

    final fullscreen = _fullscreen;
    final selection = _selection;
    void toggleControls() {
      if (!_present ||
          !permitted() ||
          selection != _selection ||
          !identical(selected, _controls.selected) ||
          fullscreen != _fullscreen) {
        return;
      }
      setState(() => _fullscreen = !fullscreen);
    }

    bool samePlayback() =>
        _present &&
        permitted() &&
        selection == _selection &&
        !_streamFailed &&
        identical(selected, _controls.selected) &&
        _samePlaybackReport(state) &&
        _latest?.chapterId == state.chapterId &&
        _controls.action == action;

    void setTimer(int minutes) {
      final live = _reportedSpeech;
      if (!permitted() ||
          _busy ||
          _streamFailed ||
          selection != _selection ||
          !identical(selected, _controls.selected) ||
          live == null ||
          live.chapterId != state.chapterId ||
          !sameSleepTimer(state, live) ||
          _latest?.chapterId != state.chapterId) {
        return;
      }
      unawaited(_run(() => widget.repository.configure(minutes: minutes)));
    }

    final stopping = _controls.stopAtChapterEnd;
    bool ownsChapter() =>
        permitted() &&
        !_fromReader &&
        !_streamFailed &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        selection == _selection &&
        identical(selected, _controls.selected) &&
        _latest?.chapterId == chapterId &&
        _controls.active;
    // The timer sheet covers this route. Invalidate its choice if playback
    // moves, even when it returns to the same chapter before dismissal.
    bool canChangeStop() =>
        ownsChapter() &&
        !_busy &&
        cacheRevision == _cacheRevision.value &&
        stopping == _controls.stopAtChapterEnd &&
        (stopping || _controls.canStopAtChapterEnd);
    void setChapterStop(bool enabled) {
      if (enabled == stopping ||
          !canChangeStop() ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      unawaited(
        _run(
          () => _controls.setStopAtChapterEnd(
            enabled,
            permitted: () =>
                ownsChapter() && ModalRoute.isCurrentOf(context) != false,
          ),
        ),
      );
    }

    final ChapterStopOption? chapterStop =
        active &&
            !_fromReader &&
            state.chapterId == chapterId &&
            !_streamFailed &&
            (stopping || _controls.canStopAtChapterEnd)
        ? (
            enabled: stopping,
            change: awaiting ? null : setChapterStop,
            invalidated: _cacheRevision,
            current: canChangeStop,
          )
        : null;

    final chapterCursor = _jumpTarget ?? _controls.offset;
    void openChapters() {
      if (book != null &&
          _present &&
          permitted() &&
          identical(widget.book, book)) {
        _scaffold.currentState?.openDrawer();
      }
    }

    void pickChapter(int index, [ChapterInfo? reviewed]) {
      if (book == null ||
          !_present ||
          !permitted() ||
          !identical(widget.book, book)) {
        return;
      }
      if (reviewed != null) {
        if (!book.canSelectLoaded(index, reviewed)) return;
        book.catalog.remember(index, reviewed);
      }
      final offset = index - book.index;
      if (offset != _controls.offset || _retarget) _selectChapter(offset);
    }

    Future<bool> expandChapters() async {
      if (book == null) return false;
      bool current() =>
          _present &&
          permitted() &&
          identical(widget.book, book) &&
          _scaffold.currentState?.isDrawerOpen == true;
      if (!current() ||
          !await book.catalog.expand(current: current) ||
          !current()) {
        return false;
      }
      setState(() {});
      return true;
    }

    final window = book?.catalog.window;
    final canPick = !awaiting || _retarget;
    bool unavailable(int target) =>
        book != null &&
        !awaiting &&
        !_fromReader &&
        book.index + target >= 0 &&
        book.index + target < book.chapterCount &&
        !book.canSelect(target);

    VoidCallback? jump(int direction) {
      final target = chapterCursor + direction;
      if (_canSelect(target)) {
        return () {
          if (samePlayback() &&
              chapterCursor == (_jumpTarget ?? _controls.offset)) {
            _selectChapter(target);
          }
        };
      }
      if (!unavailable(target)) return null;
      return () {
        if (!_busy && samePlayback() && unavailable(target)) openChapters();
      };
    }

    String? destinationTitle(int direction) {
      if (book == null) return null;
      final index = book.index + chapterCursor + direction;
      final name = book.heading(index)?.title;
      if (name == null) return null;
      return unavailable(chapterCursor + direction)
          ? labels.listeningUnavailableChapter(name)
          : name;
    }

    VoidCallback? step(bool forward) {
      if (awaiting || _controls.step(forward) == null) return null;
      return () {
        if (!samePlayback()) return;
        // The device feed can already be at a chapter edge while its
        // corresponding route event is still waiting for delivery.
        final live = _reportedSpeech;
        if (_controls.active &&
            (live == null || !(forward ? live.canNext : live.canPrevious))) {
          return;
        }
        final adjacent = _controls.step(forward);
        if (adjacent == null) return;
        unawaited(_movePassage(adjacent));
      };
    }

    final title =
        book?.heading(book.index + _controls.offset)?.title ??
        _controls.selected.title;
    final immersive = !_fromReader && _fullscreen;
    final paged = prefs?.value.paged ?? _paged;
    // The dialog covers this route. Keep its ownership tied to the exact
    // narration and playback session, independently of progressing words.
    bool pageCurrent() =>
        permitted() &&
        !_busy &&
        !_streamFailed &&
        !_finding &&
        _cacheRevision.value == cacheRevision &&
        _selection == selection &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        identical(widget.book, book) &&
        identical(_server, cacheServer) &&
        identical(_controls.selected, selected) &&
        _controls.offset == cacheOffset &&
        _latest?.chapterId == state.chapterId &&
        _latest?.phase == state.phase &&
        _scaffold.currentState?.isDrawerOpen != true &&
        _scaffold.currentState?.isEndDrawerOpen != true;
    final canReview = paged && !immersive && !awaiting && !_finding;
    final availableWidth =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final titleWidth = MediaQuery.textScalerOf(context).scale(16) * 10;
    final canRead = _readPoint() != null;
    final compact =
        availableWidth <
        56 + (3 + (book == null ? 0 : 2) + (canRead ? 1 : 0)) * 48 + titleWidth;
    final VoidCallback? find = !_canFind
        ? null
        : () {
            if (samePlayback()) unawaited(_findSpoken());
          };
    void readFromHere() {
      if (samePlayback()) unawaited(_run(_readFromHere));
    }

    final translateIcon = Icon(
      Icons.translate_rounded,
      color: _controls.translated ? theme.colorScheme.primary : null,
    );
    void translate() {
      if (!samePlayback() || !identical(widget.book, book)) return;
      unawaited(_run(() => _textVersion(translated: true, request: true)));
    }

    final player = PopScope<Object?>(
      onPopInvokedWithResult: (popped, _) {
        if (!popped || _leaving) return;
        _leaving = true;
        _cacheRevision.value++;
        final latest = _reportedSpeech ?? state;
        final ownsPlayback =
            !_fromReader ||
            _startingPoint != null && latest.chapterId == widget.chapter.id;
        if (ownsPlayback) _controls.update(latest);
        _finishStartWait();
        _controls.detach();
        unawaited(
          prefs?.leave(
            widget.repository,
            latest,
            matches: ownsPlayback && !_streamFailed && _controls.active,
          ),
        );
      },
      child: Scaffold(
        key: _scaffold,
        resizeToAvoidBottomInset: !paged,
        onDrawerChanged: (_) => _cancelledStart = true,
        onEndDrawerChanged: _settingsOpened,
        drawer: book == null || _fromReader
            ? null
            : ChapterDrawer(
                chapters: book.chapters,
                current: book.index + _controls.offset,
                window: window,
                loadAll: window == null ? null : expandChapters,
                canOpen: window == null
                    ? (i) => book.canSelect(i - book.index)
                    : null,
                canOpenLoaded: book.canSelectLoaded,
                onSelect: canPick ? pickChapter : null,
                onSelectLoaded: window != null && canPick ? pickChapter : null,
              ),
        endDrawer: _fromReader
            ? null
            : ListeningSettings(
                state: state,
                repository: widget.repository,
                // Stop is a global device command. Never send a stale drawer
                // action to a session that took over before the next frame.
                run: (command) async {
                  if (permitted() &&
                      !awaiting &&
                      identical(selected, _controls.selected) &&
                      identical(cacheServer, _server) &&
                      !_streamFailed &&
                      selection == _selection &&
                      _samePlaybackReport(state) &&
                      ModalRoute.isCurrentOf(context) != false &&
                      WidgetsBinding.instance.lifecycleState ==
                          AppLifecycleState.resumed) {
                    await _run(command);
                  }
                },
                rateShortcut: targetRate == null
                    ? null
                    : (
                        rate: targetRate,
                        apply: () {
                          final current = _latest;
                          if (!samePlayback() ||
                              _reportedSpeech?.rate != state.rate ||
                              _busy ||
                              _streamFailed ||
                              !identical(cacheServer, _server) ||
                              current == null ||
                              current.engine != state.engine ||
                              current.voice != state.voice ||
                              current.online != state.online ||
                              current.rate != state.rate ||
                              targetRate != 1 && targetRate != _lastRate) {
                            return;
                          }
                          unawaited(
                            _run(
                              () =>
                                  widget.repository.configure(rate: targetRate),
                            ),
                          );
                        },
                      ),
                setAutoPlay:
                    prefs != null &&
                        !kIsWeb &&
                        widget.repository is LocalSpeechQueue &&
                        book != null &&
                        _security != null &&
                        !_settings.incognito &&
                        (_server == null && !state.online ||
                            prefs.value.autoPlay)
                    ? (value) {
                        if (!_present ||
                            !permitted() ||
                            _settings.incognito ||
                            _streamFailed ||
                            _busy ||
                            (value &&
                                (_server != null ||
                                    _latest?.online != false))) {
                          return;
                        }
                        unawaited(_run(() => prefs.update(autoPlay: value)));
                      }
                    : null,
                voiceManager: voiceManager,
                // Installing a voice leaves the app temporarily. Keep the
                // picker bound to its narration across an ordinary resume.
                canChooseVoice: () =>
                    mounted &&
                    !_leaving &&
                    !_busy &&
                    !_streamFailed &&
                    _security?.sealed != true &&
                    voicePrivacy == _settings.incognito &&
                    selection == _selection &&
                    identical(voiceManager, widget.voiceManager) &&
                    identical(device, widget.repository) &&
                    _reportedSpeech?.chapterId == state.chapterId &&
                    _server == null &&
                    identical(selected, _controls.selected),
                server: _server,
                cacheChapter: selected,
                cacheBook: book,
                cacheCurrent: cacheCurrent,
                cacheInvalidated: _cacheRevision,
                setServer: widget.serversEnabled
                    ? (value) {
                        if (!permitted() ||
                            !widget.serversEnabled ||
                            awaiting ||
                            _busy ||
                            _streamFailed ||
                            selection != _selection ||
                            !_samePlaybackReport(state) ||
                            (state.phase != SpeechPhase.idle &&
                                state.phase != SpeechPhase.failed) ||
                            !identical(selected, _controls.selected) ||
                            _controls.active) {
                          return;
                        }
                        _controls.revokeLocal();
                        if (!identical(_server, value)) {
                          _lastRate = null;
                          _cacheRevision.value++;
                        }
                        setState(() => _server = value);
                      }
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
                    : (value) {
                        if (samePlayback()) {
                          unawaited(
                            _run(() => _textVersion(translated: value)),
                          );
                        }
                      },
                manageRules: book == null
                    ? null
                    : () {
                        if (samePlayback()) {
                          unawaited(
                            _run(
                              () =>
                                  _textVersion(translated: false, rules: true),
                            ),
                          );
                        }
                      },
                awaiting: awaiting,
                continuous: _controls.automatic,
                setContinuous: !_controls.canContinue
                    ? null
                    : (value) {
                        if (!samePlayback()) return;
                        unawaited(
                          _run(
                            () => _controls.setContinuous(
                              value,
                              permitted: () =>
                                  permitted() &&
                                  selection == _selection &&
                                  identical(selected, _controls.selected),
                            ),
                          ),
                        );
                      },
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
                clearResume: () {
                  if (samePlayback()) unawaited(_clearResume());
                },
                recoverPosition: _olderFor == _controls.selected.id
                    ? () {
                        if (samePlayback()) unawaited(_recoverPosition());
                      }
                    : null,
                onSleepTimer: awaiting ? null : setTimer,
                chapterStop: chapterStop,
              ),
        appBar: immersive
            ? null
            : AppBar(
                backgroundColor:
                    theme.appBarTheme.backgroundColor != null &&
                        theme.appBarTheme.backgroundColor !=
                            theme.colorScheme.surface
                    ? theme.appBarTheme.backgroundColor
                    : theme.colorScheme.surfaceContainerLow,
                elevation:
                    theme.colorScheme.surface ==
                        theme.colorScheme.surfaceContainerHighest
                    ? 0
                    : 4,
                scrolledUnderElevation: 0,
                surfaceTintColor: Colors.transparent,
                shadowColor: theme.colorScheme.shadow.withValues(alpha: .4),
                shape: readingTopBarShape(context),
                leading: const BackButton(),
                titleSpacing: Space.xs,
                title: Tooltip(
                  message: title,
                  excludeFromSemantics: true,
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                actions: _fromReader
                    ? [
                        if (state.phase != SpeechPhase.idle || active)
                          IconButton(
                            icon: const Icon(Icons.stop_circle_outlined),
                            tooltip: labels.stop,
                            onPressed: awaiting
                                ? null
                                : () {
                                    unawaited(
                                      widget.repository
                                          .command(SpeechAction.stop)
                                          .catchError((Object _) {}),
                                    );
                                    Navigator.of(context).maybePop();
                                  },
                          ),
                      ]
                    : [
                        if (book != null)
                          IconButton(
                            icon: const Icon(
                              Icons.format_list_numbered_rounded,
                            ),
                            tooltip: labels.content,
                            onPressed: openChapters,
                          ),
                        if (compact)
                          MenuAnchor(
                            menuChildren: [
                              MenuItemButton(
                                leadingIcon: const Icon(Icons.search_rounded),
                                onPressed: find,
                                child: Text(labels.listeningFindSpoken),
                              ),
                              if (canRead)
                                MenuItemButton(
                                  leadingIcon: const Icon(
                                    Icons.menu_book_rounded,
                                  ),
                                  onPressed: awaiting ? null : readFromHere,
                                  child: Text(labels.listeningReadFromHere),
                                ),
                              MenuItemButton(
                                leadingIcon: const Icon(
                                  Icons.fullscreen_rounded,
                                ),
                                onPressed: toggleControls,
                                child: Text(labels.fullscreen),
                              ),
                              if (book != null)
                                MenuItemButton(
                                  leadingIcon: translateIcon,
                                  onPressed: awaiting ? null : translate,
                                  child: Text(labels.translateChapter),
                                ),
                            ],
                            builder: (context, controller, _) => IconButton(
                              tooltip: labels.more,
                              icon: const Icon(Icons.more_vert),
                              onPressed: () => controller.isOpen
                                  ? controller.close()
                                  : controller.open(),
                            ),
                          )
                        else
                          IconButton(
                            icon: const Icon(Icons.fullscreen_rounded),
                            tooltip: labels.fullscreen,
                            onPressed: toggleControls,
                          ),
                        if (!compact)
                          IconButton(
                            icon: const Icon(Icons.search_rounded),
                            tooltip: labels.listeningFindSpoken,
                            onPressed: find,
                          ),
                        if (canRead && !compact)
                          IconButton(
                            icon: const Icon(Icons.menu_book_rounded),
                            tooltip: labels.listeningReadFromHere,
                            onPressed: awaiting ? null : readFromHere,
                          ),
                        if (book != null && !compact)
                          IconButton(
                            icon: translateIcon,
                            tooltip: labels.translateChapter,
                            onPressed: awaiting ? null : translate,
                          ),
                        SleepTimerTile(
                          minutes: state.minutes,
                          deadline: state.sleepDeadline,
                          compact: true,
                          onChanged: awaiting ? null : setTimer,
                          chapterStop: chapterStop,
                        ),
                        if (state.phase != SpeechPhase.idle || active)
                          IconButton(
                            icon: const Icon(Icons.stop_circle_outlined),
                            tooltip: labels.stop,
                            onPressed: awaiting
                                ? null
                                : () {
                                    unawaited(
                                      widget.repository
                                          .command(SpeechAction.stop)
                                          .catchError((Object _) {}),
                                    );
                                    Navigator.of(context).maybePop();
                                  },
                          ),
                      ],
              ),
        body: LayoutBuilder(
          builder: (context, box) => Column(
            children: [
              // A changing viewport height would repaginate the chapter on
              // both edges of every playback command.
              SizedBox(
                height: Space.xs,
                child:
                    _present &&
                        (_busy ||
                            (active && state.phase == SpeechPhase.preparing))
                    ? const LoadingBar()
                    : null,
              ),
              if (issue != null || other)
                // Short landscape windows and large text can leave no room
                // for the transcript's controls below a recovery message.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: (box.maxHeight - Space.xs - Space.target).clamp(
                      0.0,
                      box.maxHeight / 2,
                    ),
                  ),
                  child: SingleChildScrollView(
                    primary: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (issue != null && failedJump != null)
                          Padding(
                            padding: const EdgeInsetsDirectional.only(
                              start: Space.lg,
                              end: Space.sm,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Semantics(
                                    liveRegion: true,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (failedJump.title case final name?)
                                          MetadataLabel(
                                            name,
                                            style: theme.textTheme.labelLarge,
                                          ),
                                        Text(
                                          issue,
                                          style: TextStyle(
                                            color: theme.colorScheme.error,
                                          ),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                if (failedJump.retry case final retry?)
                                  Flexible(
                                    child: TextButton(
                                      onPressed: awaiting ? null : retry,
                                      child: Text(labels.retry),
                                    ),
                                  ),
                                if (immersive && book != null)
                                  IconButton(
                                    tooltip: labels.content,
                                    icon: const Icon(
                                      Icons.format_list_numbered_rounded,
                                    ),
                                    onPressed: openChapters,
                                  ),
                              ],
                            ),
                          )
                        else
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              issue ??
                                  (_fromReader || state.title.trim().isEmpty
                                      ? labels.listeningReplaceCurrent
                                      : labels.speechReplacePlaying(
                                          state.title,
                                        )),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: issue == null
                                    ? null
                                    : theme.colorScheme.error,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        if (issue == null && rejoin != null)
                          TextButton.icon(
                            icon: const Icon(Icons.headphones_rounded),
                            label: Text(labels.listeningFlowReturnToSpeech),
                            onPressed: awaiting
                                ? null
                                : () {
                                    if (samePlayback()) {
                                      _selectChapter(
                                        rejoin,
                                        rejoinId: state.chapterId,
                                      );
                                    }
                                  },
                          ),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: ValueListenableBuilder(
                  valueListenable: _marker,
                  builder: (context, marker, _) => ListeningText(
                    key: ValueKey(chapterId),
                    passages: passages,
                    offset: _position.value,
                    position: _position,
                    speechActive: !_fromReader && active && !_streamFailed,
                    canSeek: !_fromReader && !awaiting && _present,
                    seeking: _seeking,
                    focus: marker?.focus,
                    highlight: options.highlight,
                    followSpeech: _fromReader || options.followSpeech,
                    revealRequest: _revealRequest,
                    findRange: _findRange,
                    settings: _paper,
                    style: options.style,
                    paged: paged,
                    pageCurrent: canReview ? pageCurrent : null,
                    pageJumps: paged ? _pageJumps : null,
                    translated: book?.isTranslated == true,
                    onSeek: (offset) {
                      if (awaiting || !samePlayback()) return;
                      unawaited(_movePassage(() => _controls.seek(offset)));
                    },
                    onBoundary: (action) {
                      if (!_fromReader &&
                          _present &&
                          identical(selected, _controls.selected)) {
                        jump(action == ReadingAction.forward ? 1 : -1)?.call();
                      }
                    },
                    fullscreen: immersive,
                    toggleControls: toggleControls,
                  ),
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar: _fromReader
            ? SafeArea(
                minimum: const EdgeInsets.all(Space.sm),
                child: FilledButton.icon(
                  onPressed: awaiting
                      ? null
                      : () {
                          if (samePlayback()) unawaited(_run(_playPoint));
                        },
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(labels.listeningPlayFromHere),
                ),
              )
            : immersive
            ? null
            : PlaybackBar(
                label: label,
                playing: playing,
                paused: action == SpeechAction.resume,
                toggle: awaiting
                    ? null
                    : () {
                        if (samePlayback()) unawaited(_run(_toggle));
                      },
                previousChapter: jump(-1),
                nextChapter: jump(1),
                previousChapterTitle: destinationTitle(-1),
                nextChapterTitle: destinationTitle(1),
                previousParagraph: step(false),
                nextParagraph: step(true),
                settings: !_present || !permitted()
                    ? null
                    : () {
                        if (_present &&
                            permitted() &&
                            selection == _selection &&
                            identical(selected, _controls.selected)) {
                          _scaffold.currentState?.openEndDrawer();
                        }
                      },
              ),
      ),
    );
    return CallbackShortcuts(
      bindings: {
        if (find != null) ...{
          const SingleActivator(
            LogicalKeyboardKey.keyF,
            control: true,
            includeRepeats: false,
          ): find,
          const SingleActivator(
            LogicalKeyboardKey.keyF,
            meta: true,
            includeRepeats: false,
          ): find,
        },
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent) _cancelledStart = true;
          if (canReview &&
              _present &&
              const SingleActivator(
                LogicalKeyboardKey.keyG,
                includeRepeats: false,
              ).accepts(event, HardwareKeyboard.instance) &&
              pageCurrent() &&
              ModalRoute.isCurrentOf(context) == true &&
              FocusManager.instance.primaryFocus?.context
                      ?.findAncestorWidgetOfExactType<EditableText>() ==
                  null) {
            _pageJumps.value++;
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Listener(
          onPointerDown: (_) => _cancelledStart = true,
          onPointerSignal: (_) => _cancelledStart = true,
          child: player,
        ),
      ),
    );
  }

  Future<void> _settingsOpened(bool open) async {
    _cancelledStart = true;
    final request = ++_resumeRequest;
    if (!open) {
      if (_olderFor != null) setState(() => _olderFor = null);
      return;
    }
    final id = _controls.selected.id;
    final permitted = _permission();
    bool current() =>
        permitted() &&
        request == _resumeRequest &&
        _controls.selected.id == id &&
        _scaffold.currentState?.isEndDrawerOpen == true;
    if (!permitted()) return;
    try {
      if (await _controls.hasPreviousPosition() && current()) {
        setState(() => _olderFor = id);
      }
    } on MissingPluginException {
      // An older host has no explicit recovery operation.
    } on PlatformException {
      if (current()) {
        setState(() {
          _failedJump = null;
          _failure = (labels) => labels.speechUnavailable;
        });
      }
    }
  }

  Future<void> _recoverPosition() async {
    final permitted = _permission();
    final chapter = _controls.selected;
    if (!permitted() || _olderFor != chapter.id) return;
    _scaffold.currentState?.closeEndDrawer();
    await _run(() async {
      var accepted = true;
      await _controls.recoverPosition(() async {
        if (!permitted()) return false;
        final labels = context.l10n;
        final approved = await confirmReaderAction(
          context,
          labels.speechOlderConfirm,
          labels.speechOlderDuplicate,
          action: labels.speechOlderUse,
        );
        accepted = approved && permitted();
        return accepted;
      });
      if (!accepted ||
          !permitted() ||
          _controls.active ||
          !identical(chapter, _controls.selected)) {
        return;
      }
      final offset = _controls.cursor;
      if (_validOffset(chapter, offset)) {
        _restored = (narration: chapter, offset: offset);
      }
    });
  }

  Future<void> _clearResume() async {
    final permitted = _permission();
    final selection = _selection;
    final request = _resumeRequest;
    final state = _latest;
    final chapter = _controls.selected;
    bool current() =>
        permitted() &&
        !_busy &&
        !_streamFailed &&
        !_settings.incognito &&
        selection == _selection &&
        request == _resumeRequest &&
        identical(chapter, _controls.selected) &&
        state != null &&
        _samePlaybackReport(state) &&
        _reportedSpeech?.hasPosition == true &&
        _latest?.hasPosition == true &&
        ModalRoute.isCurrentOf(context) != false &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!current()) return;
    final labels = context.l10n;
    final confirmed = await confirmReaderAction(
      context,
      labels.speechConfirmClear,
      labels.speechClearDetail,
      action: labels.clear,
    );
    if (confirmed && current()) {
      await _run(() => widget.repository.command(SpeechAction.clearResume));
    }
  }
}
