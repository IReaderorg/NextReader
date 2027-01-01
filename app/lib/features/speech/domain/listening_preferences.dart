import 'dart:async';

import 'playback.dart';
import 'listening_style.dart';
import 'speech.dart';

class ListeningOptions {
  const ListeningOptions({
    this.nativeMerge = 0,
    this.remoteMerge = 0,
    this.autoPlay = false,
    this.autoNext = false,
    this.pauseOnExit = false,
    this.followSpeech = true,
    this.paged = false,
    this.highlight = true,
    this.sentences = false,
    this.immersive = false,
    this.style = const ListeningStyle(),
  });
  static const mergePresets = [0, 100, 200, 300];
  final int nativeMerge, remoteMerge;
  final bool autoPlay;
  final bool autoNext;
  final bool pauseOnExit;
  final bool followSpeech;
  final bool paged;
  final bool highlight;
  final bool sentences;
  final bool immersive;
  final ListeningStyle style;
}

abstract interface class ListeningStore {
  Future<ListeningOptions> load();
  Future<void> save(ListeningOptions options);
}

class ListeningSaveFailure implements Exception {
  const ListeningSaveFailure();
}

class ListeningPreferences {
  ListeningPreferences(this._store);
  final ListeningStore _store;
  final _updates = StreamController<ListeningOptions>.broadcast();
  Stream<ListeningOptions> get changes => _updates.stream;
  ListeningOptions _value = const ListeningOptions();
  ListeningOptions get value => _value;
  Future<void>? _loading;
  Future<void>? _writes;
  bool _loaded = false;

  Future<void> load() => _loaded ? Future.value() : _loading ??= _read();

  Future<void> _read() async {
    try {
      _value = await _store.load();
      _loaded = true;
      _updates.add(_value);
    } on Exception {
      // Old or unreadable flags must never prevent playback.
    } finally {
      _loading = null;
    }
  }

  Future<void> update({
    int? nativeMerge,
    int? remoteMerge,
    bool? autoPlay,
    bool? autoNext,
    bool? pauseOnExit,
    bool? followSpeech,
    bool? paged,
    bool? highlight,
    bool? sentences,
    bool? immersive,
    ListeningStyle? style,
  }) {
    final change = (_writes ?? Future<void>.value()).then((_) async {
      await load();
      final next = ListeningOptions(
        nativeMerge: nativeMerge ?? _value.nativeMerge,
        remoteMerge: remoteMerge ?? _value.remoteMerge,
        autoPlay: autoPlay ?? _value.autoPlay,
        autoNext: autoNext ?? _value.autoNext,
        pauseOnExit: pauseOnExit ?? _value.pauseOnExit,
        followSpeech: followSpeech ?? _value.followSpeech,
        paged: paged ?? _value.paged,
        highlight: highlight ?? _value.highlight,
        sentences: sentences ?? _value.sentences,
        immersive: immersive ?? _value.immersive,
        style: style ?? _value.style,
      );
      try {
        await _store.save(next);
      } on Exception {
        throw const ListeningSaveFailure();
      }
      _value = next;
      _updates.add(_value);
    });
    final pending = change.catchError((Object _) {});
    _writes = pending;
    unawaited(
      pending.then((_) {
        if (identical(_writes, pending)) _writes = null;
      }),
    );
    return change;
  }

  /// Only Back from the player calls this. Backgrounding and closing drawers
  /// leave the media session running.
  Future<void> leave(
    SpeechRepository repository,
    SpeechState state, {
    required bool matches,
  }) async {
    if (!matches || !_value.pauseOnExit || !state.playWhenReady) return;
    try {
      await repository.command(SpeechAction.pause);
    } on Exception {
      // A disappearing platform service must not block navigation.
    }
  }
}
