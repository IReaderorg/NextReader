import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../library/domain/library.dart';
import '../../reader/domain/reader_options.dart';
import '../../statistics/reading_activity.dart';
import '../../translation/translation.dart';
import '../domain/listening_book.dart';
import '../domain/listening_preferences.dart';
import '../domain/narration_sequence.dart';
import '../domain/passage.dart';
import '../domain/playback.dart';
import '../domain/speech.dart';
import '../domain/voices.dart';
import '../speech_services.dart';
import 'listening_settings.dart';
import 'listening_text.dart';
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
  required String? translated,
  required bool showOriginal,
  required ReadingPreferences settings,
}) async {
  if (!speechSupported) return;
  final sessions = StatisticsScope.of(context);
  final source = ListeningBook(
    book: book,
    index: index,
    chapters: chapters,
    original: original,
    displayed: displayed,
    translated: translated,
    showOriginal: showOriginal,
    read: (position) => library.read(book.id, position),
    prepare: (text) => applyReadingRules(bookId: book.id, text: text),
    register: (narration, index) =>
        sessions?.register(narration, (bookId: book.id, index: index)),
  );
  await listeningPreferences.load();
  if (!context.mounted) return;
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => SpeechSheet(
        chapter: source.opened,
        repository: speechRepository,
        sequence: speechSequence,
        voiceManager: voiceRepository,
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
  final ListeningPreferences? preferences;

  @override
  State<SpeechSheet> createState() => _SpeechSheetState();
}

class _SpeechSheetState extends State<SpeechSheet> {
  final _scaffold = GlobalKey<ScaffoldState>();
  late final _settings = widget.settings ?? ReadingPreferences(null);
  late Narration _selected = widget.chapter;
  int _offset = 0;
  int? _requested;
  bool _fullscreen = false;
  bool _paged = false;
  bool _leaving = false;
  SpeechPassages? _passages;
  String? _failure;
  bool _busy = false;
  bool? _continue;
  late final _sequence =
      widget.sequence ?? NarrationSequence(widget.repository);
  late final StreamSubscription<void> _updates;

  @override
  void initState() {
    super.initState();
    _continue = widget.preferences?.value.autoNext;
    _updates = _sequence.updates.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    unawaited(_updates.cancel());
    if (widget.settings == null) _settings.dispose();
    super.dispose();
  }

  void _select(Narration chapter, int offset) {
    if (_selected.id == chapter.id && _offset == offset) return;
    _selected = chapter;
    _offset = offset;
    _passages = null;
    _requested = null;
  }

  Future<void> _toggle(SpeechState state) async {
    final chapter = _selected;
    final loader = widget.loadNextChapter;
    final starting = state.actionFor(chapter) == SpeechAction.start;
    if (starting) await _sequence.disable();
    if (!mounted || _leaving) return;
    await ToggleNarration(widget.repository)(
      chapter,
      state,
      offset: _requested,
    );
    if (starting) {
      _requested = null;
      if (loader != null && (_continue == true || _offset != 0)) {
        unawaited(
          _sequence.enable(
            chapter.id,
            loader,
            origin: widget.chapter.id,
            offset: _offset,
            automatic: _continue == true,
          ),
        );
      }
    }
  }

  Future<void> _setContinuous(
    bool value,
    SpeechState state,
    bool active,
  ) async {
    await widget.preferences?.update(autoNext: value);
    _continue = value;
    if (!active || !mounted) return;
    if (value || _offset != 0) {
      await _sequence.enable(
        state.chapterId!,
        widget.loadNextChapter!,
        current: state,
        origin: widget.chapter.id,
        offset: _offset,
        automatic: value,
      );
    } else {
      await _sequence.disable();
    }
  }

  Future<void> _jump(SpeechState state, int target, bool active) async {
    final load = widget.loadNextChapter;
    final available = widget.chapterAvailable;
    if (load == null ||
        available == null ||
        !available(target) ||
        target == _offset) {
      return;
    }
    if (!active) {
      final chapter = await load(target);
      if (chapter != null &&
          mounted &&
          !_leaving &&
          available(target) &&
          chapter.text.trim().isNotEmpty) {
        _select(chapter, target);
        return;
      }
    } else if (await _sequence.jump(
      origin: widget.chapter.id,
      after: state.chapterId!,
      direction: target - _offset,
      load: load,
      available: available,
      automatic: _continue ?? _sequence.automatic,
      active: () => mounted && !_leaving,
    )) {
      return;
    }
    _failure = 'This chapter is no longer available for playback.';
  }

  Future<void> _seek(int target, bool active) async {
    if (!active) {
      _requested = target;
    } else if (!await widget.repository.seekTo(_selected.id, target)) {
      _failure = 'Playback moved to another chapter.';
    }
  }

  Future<void> _run(Future<void> Function() command) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      await command();
    } on ListeningSaveFailure {
      _failure = 'Could not save this listening preference.';
    } on PlatformException catch (error) {
      _failure = error.message ?? 'Couldn’t reach the speech engine.';
    } on ArgumentError {
      _failure = 'This chapter has no readable text.';
    } on MissingPluginException {
      _failure = 'Speech is unavailable on this device.';
    } catch (_) {
      _failure = 'Could not load this chapter.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => ReadingScope(
    preferences: _settings,
    child: ListenableBuilder(
      listenable: _settings,
      builder: (context, _) => StreamBuilder<SpeechState>(
        stream: widget.repository.changes,
        initialData: _sequence.latest,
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
    final origin = widget.chapter.id;
    final continued = _sequence.owns(origin, state.chapterId);
    if (continued) {
      final confirmed = _sequence.playing(state.chapterId);
      if (confirmed != null) {
        _select(confirmed, _sequence.offsetFor(origin, state.chapterId));
      }
    }
    final action = state.actionFor(_selected);
    final active = action != SpeechAction.start;
    final playing = action == SpeechAction.pause;
    final awaiting = !event.hasData || _busy;
    final passages = _passages ??= SpeechPassages(_selected.text);
    final cursor = active
        ? state.offset ?? (state.progress * _selected.text.length).round()
        : _requested ?? passages.first?.start ?? 0;
    final focus = passages.at(cursor, sentence: options.sentences);
    final issue =
        _failure ??
        state.error ??
        (event.hasError ? 'Speech is unavailable on this device.' : null);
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
    void select(int target) => _run(() => _jump(state, target, active));
    VoidCallback? jump(int direction) {
      final target = _offset + direction;
      if (awaiting ||
          widget.loadNextChapter == null ||
          widget.chapterAvailable?.call(target) != true) {
        return null;
      }
      return () => select(target);
    }

    VoidCallback? step(bool forward) {
      if (awaiting) return null;
      if (active) {
        if (!(forward ? state.canNext : state.canPrevious)) return null;
        return () => _run(
          () => widget.repository.command(
            forward ? SpeechAction.next : SpeechAction.previous,
          ),
        );
      }
      final target = passages.neighbor(cursor, forward: forward);
      return target == null
          ? null
          : () => setState(() => _requested = target.start);
    }

    final title = book == null
        ? _selected.title
        : book.chapters[book.index + _offset].title;
    return PopScope<void>(
      onPopInvokedWithResult: (popped, _) {
        if (!popped || _leaving) return;
        _leaving = true;
        unawaited(prefs?.leave(widget.repository, state, matches: active));
      },
      child: Scaffold(
        key: _scaffold,
        drawer: book == null
            ? null
            : ListeningChapters(
                book: book,
                offset: _offset,
                select: awaiting ? null : select,
              ),
        endDrawer: ListeningSettings(
          state: state,
          repository: widget.repository,
          run: _run,
          voiceManager: widget.voiceManager,
          preferences: prefs,
          settings: _settings,
          awaiting: awaiting,
          continuous: _continue ?? (continued && _sequence.automatic),
          setContinuous: widget.loadNextChapter == null
              ? null
              : (value) => _run(() => _setContinuous(value, state, active)),
          nextStatus: continued && _sequence.loadFailed
              ? 'The next chapter could not be loaded.'
              : continued && _sequence.lastChapter
              ? 'This is the last chapter.'
              : null,
          paged: _paged,
          setPaged: (value) => setState(() => _paged = value),
          clearResume: _clearResume,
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
            if (_busy || (active && state.phase == SpeechPhase.preparing))
              const LinearProgressIndicator(),
            if (issue != null || other)
              Semantics(
                liveRegion: true,
                child: Text(
                  issue ??
                      'Listening to ${state.title}. Starting here will replace it.',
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
                key: ValueKey(_selected.id),
                passages: passages,
                offset: cursor,
                focus: focus,
                highlight: options.highlight,
                settings: _settings,
                paged: _paged,
                translated: book?.isTranslated == true,
                onSeek: (offset) {
                  if (!awaiting) _run(() => _seek(offset, active));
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
                toggle: awaiting ? null : () => _run(() => _toggle(state)),
                previousChapter: jump(-1),
                nextChapter: jump(1),
                previousParagraph: step(false),
                nextParagraph: step(true),
                settings: () => _scaffold.currentState?.openEndDrawer(),
              ),
      ),
    );
  }

  Future<void> _clearResume() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear listening position?'),
        content: const Text(
          'The last saved spot will be removed. Your voice settings and reading progress will stay the same.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await _run(() => widget.repository.command(SpeechAction.clearResume));
    }
  }
}
