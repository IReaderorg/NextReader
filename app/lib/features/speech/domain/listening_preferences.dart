import 'dart:async';

import 'playback.dart';
import 'speech.dart';

class ListeningOptions {
  const ListeningOptions({
    this.autoNext = false,
    this.pauseOnExit = true,
    this.highlight = true,
    this.sentences = false,
  });
  final bool autoNext;
  final bool pauseOnExit;
  final bool highlight;
  final bool sentences;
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
  Future<void> _writes = Future.value();

  Future<void> load() => _loading ??= _read();

  Future<void> _read() async {
    try {
      _value = await _store.load();
      _updates.add(_value);
    } on Exception {
      // Old or unreadable flags must never prevent playback.
      _loading = null;
    }
  }

  Future<void> update({
    bool? autoNext,
    bool? pauseOnExit,
    bool? highlight,
    bool? sentences,
  }) {
    final change = _writes.then((_) async {
      await load();
      final next = ListeningOptions(
        autoNext: autoNext ?? _value.autoNext,
        pauseOnExit: pauseOnExit ?? _value.pauseOnExit,
        highlight: highlight ?? _value.highlight,
        sentences: sentences ?? _value.sentences,
      );
      try {
        await _store.save(next);
      } on Exception {
        throw const ListeningSaveFailure();
      }
      _value = next;
      _updates.add(_value);
    });
    _writes = change.catchError((Object _) {});
    return change;
  }

  /// Only Back from the player calls this. Backgrounding and closing drawers
  /// leave the media session running.
  Future<void> leave(
    SpeechRepository repository,
    SpeechState state, {
    required bool matches,
  }) async {
    if (!matches ||
        !_value.pauseOnExit ||
        (state.phase != SpeechPhase.speaking &&
            state.phase != SpeechPhase.preparing)) {
      return;
    }
    try {
      await repository.command(SpeechAction.pause);
    } on Exception {
      // A disappearing platform service must not block navigation.
    }
  }
}
