import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../settings.dart';
import '../speech/domain/speech.dart';
import '../speech/speech_services.dart';
import 'data/quotes_store.dart';
import 'domain/quotes.dart';
import 'domain/reading_clock.dart';
import 'domain/statistics.dart';
export 'domain/statistics_sync_signal.dart'
    show notifyStatisticsSynced, statisticsSyncEvents;
export 'presentation/quotes_page.dart' show showQuoteEditor;

final QuoteRepository quoteRepository = createQuoteStore();

/// The visual reader and Android/Windows narration share one active interval.
/// Only associate speech from this app session with a book, never a title match.
final class ReadingActivity {
  ReadingActivity(
    StatisticsRepository repository,
    this.preferences, {
    void Function()? onSessionEnded,
  }) : clock = ReadingClock(
         repository,
         onError: () => debugPrint('Unable to record reading time.'),
         onSessionEnded: onSessionEnded,
       ) {
    preferences.addListener(_sync);
    _lifecycle = AppLifecycleListener(onStateChange: (state) => _sync());
    _sync();
  }
  final ReadingPreferences preferences;
  final ReadingClock clock;
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<SpeechState>? _speech;
  final _chapters = <String, ReadingPlace>{};
  bool _disposed = false;
  bool get _enabled => preferences.trackReading && !preferences.incognito;

  void _sync() {
    if (!_enabled) _chapters.clear();
    clock.configure(
      enabled: _enabled,
      foreground:
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
    );
  }

  void register(Narration chapter, ReadingPlace place) {
    if (_disposed || !_enabled || !speechSupported) return;
    _chapters.remove(chapter.id);
    _chapters[chapter.id] = place;
    while (_chapters.length > 4) {
      _chapters.remove(_chapters.keys.first);
    }
    _speech ??= speechRepository.changes.listen(
      (state) {
        final active =
            state.phase == SpeechPhase.speaking ||
            state.phase == SpeechPhase.preparing;
        final current = active ? _chapters[state.chapterId] : null;
        clock.listen(current, state.progress);
      },
      onError: (Object _) => clock.listen(null, 0),
      onDone: () {
        clock.listen(null, 0);
        _speech = null;
      },
    );
  }

  void forgetLibrary() {
    _chapters.clear();
    clock.forgetPlaces();
  }

  void dispose() {
    _disposed = true;
    preferences.removeListener(_sync);
    _lifecycle.dispose();
    unawaited(_speech?.cancel());
    unawaited(clock.close());
  }
}

class StatisticsScope extends InheritedWidget {
  const StatisticsScope({
    super.key,
    required this.activity,
    required super.child,
  });
  final ReadingActivity? activity;
  static ReadingActivity? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<StatisticsScope>()?.activity;
  @override
  bool updateShouldNotify(StatisticsScope oldWidget) =>
      activity != oldWidget.activity;
}
