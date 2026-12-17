import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/listening_preferences.dart';

/// A single versioned write contains behavior flags only, never reading data.
final class LocalListeningStore implements ListeningStore {
  static const _key = 'speech.playback.v1';

  @override
  Future<ListeningOptions> load() async {
    final preferences = await SharedPreferences.getInstance();
    final raw = preferences.get(_key);
    if (raw is! String || raw.length > 1024) return const ListeningOptions();
    final json = jsonDecode(raw);
    if (json is! Map<String, dynamic>) return const ListeningOptions();
    return ListeningOptions(
      autoNext: json['autoNext'] == true,
      pauseOnExit: json['pauseOnExit'] != false,
      highlight: json['highlight'] != false,
      sentences: json['sentences'] == true,
    );
  }

  @override
  Future<void> save(ListeningOptions options) async {
    final preferences = await SharedPreferences.getInstance();
    final written = await preferences.setString(
      _key,
      jsonEncode({
        'autoNext': options.autoNext,
        'pauseOnExit': options.pauseOnExit,
        'highlight': options.highlight,
        'sentences': options.sentences,
      }),
    );
    if (!written) throw const ListeningSaveFailure();
  }
}
