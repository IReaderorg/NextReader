import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../reader/domain/reader_options.dart';
import '../domain/listening_preferences.dart';
import '../domain/listening_style.dart';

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
    const fallback = ListeningStyle();
    int argb(String key, int value) {
      final stored = json[key];
      return stored is int &&
              (stored >= 0xff000000 || key == 'mark' && stored == 0) &&
              stored <= 0xffffffff
          ? stored
          : value;
    }

    int merge(Object? value) =>
        value is int && ListeningOptions.mergePresets.contains(value)
        ? value
        : 0;
    final size = json['size'];
    return ListeningOptions(
      immersive: json['immersive'] == true,
      style: ListeningStyle(
        custom: json['custom'] == true,
        background: argb('background', fallback.background),
        current: argb('current', fallback.current),
        other: argb('other', fallback.other),
        mark: argb('mark', fallback.mark),
        size: size is int && size >= 14 && size <= 36 ? size : fallback.size,
        alignment: ProseAlignment.values.firstWhere(
          (v) => v.name == json['alignment'],
          orElse: () => fallback.alignment,
        ),
      ),
      nativeMerge: merge(json['nativeMerge']),
      remoteMerge: merge(json['remoteMerge']),
      autoPlay: json['autoPlay'] == true,
      autoNext: json['autoNext'] == true,
      pauseOnExit: json['pauseOnExit'] == true && json['pauseOnExitV2'] == true,
      followSpeech: json['followSpeech'] != false,
      paged: json['paged'] == true,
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
        'immersive': options.immersive,
        'custom': options.style.custom,
        'background': options.style.background,
        'current': options.style.current,
        'other': options.style.other,
        'mark': options.style.mark,
        'size': options.style.size,
        'alignment': options.style.alignment.name,
        'nativeMerge': options.nativeMerge,
        'remoteMerge': options.remoteMerge,
        if (options.autoPlay) 'autoPlay': true,
        'autoNext': options.autoNext,
        'pauseOnExit': options.pauseOnExit,
        'pauseOnExitV2': true,
        'followSpeech': options.followSpeech,
        'paged': options.paged,
        'highlight': options.highlight,
        'sentences': options.sentences,
      }),
    );
    if (!written) throw const ListeningSaveFailure();
  }
}
