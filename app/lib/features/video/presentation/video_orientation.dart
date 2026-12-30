import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Only visible video routes own an override. Omnira normally leaves the
/// orientation to the OS, including before a local file has been selected.
final class VideoOrientation {
  static bool supported(BuildContext context) {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.android &&
            defaultTargetPlatform != TargetPlatform.iOS)) {
      return false;
    }
    // Use the display, not a letterboxed window, to avoid a resize/lock loop.
    // Leave large screens to Android's adaptive and iPad multitasking policies.
    final display = View.of(context).display;
    final shortest = display.size.shortestSide / display.devicePixelRatio;
    return shortest > 0 && shortest < 600;
  }

  // Route transitions can briefly leave both shells mounted. Releasing an old
  // shell must never clear the newer shell's choice.
  static final _players = <VideoOrientation, bool>{};
  static bool? _sent;
  static bool _busy = false;
  static bool _refresh = false;

  static bool? get _desired => _players.isEmpty ? null : _players.values.last;

  void request(bool? landscape, {bool resumed = false}) {
    if (landscape == null) {
      if (_players.remove(this) == null) return;
    } else {
      if (_players[this] == landscape && !resumed) return;
      _players[this] = landscape;
      if (resumed && _players.keys.last == this) _refresh = true;
    }
    if (!_busy) unawaited(_apply());
  }

  static Future<void> _apply() async {
    _busy = true;
    try {
      // Re-read after each platform reply. A switch or pop can supersede any
      // number of queued turns before the platform has applied the first one.
      while (_refresh || _sent != _desired) {
        _refresh = false;
        _sent = _desired;
        try {
          await SystemChrome.setPreferredOrientations(switch (_sent) {
            true => const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ],
            false => const [DeviceOrientation.portraitUp],
            null => const [],
          });
        } on PlatformException {
          // Window policy can refuse a request. Leave playback untouched.
        } on MissingPluginException {
          // Some embedded views do not expose system orientation controls.
        }
      }
    } finally {
      _busy = false;
    }
  }
}
