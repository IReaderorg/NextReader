import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:material_ui/material_ui.dart'
    show AppLifecycleState, WidgetsBinding;

bool? _debugWebOverride;

/// Overrides `kIsWeb` for reader lifecycle checks in widget tests.
@visibleForTesting
set debugReaderIsWeb(bool? value) => _debugWebOverride = value;

bool get _readerIsWeb => _debugWebOverride ?? kIsWeb;

/// Whether [state] counts as foreground for reader actions and chapter loading.
///
/// Treats `null` (startup or web hot-restart before the first platform
/// lifecycle notification) as foreground, and on web treats `inactive` (an
/// unfocused but still visible browser tab) as foreground while still treating
/// `hidden`, `paused`, and `detached` as background.
bool isReaderForegroundState(AppLifecycleState? state, {bool? isWeb}) =>
    switch (state) {
      null || AppLifecycleState.resumed => true,
      AppLifecycleState.inactive => isWeb ?? _readerIsWeb,
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => false,
    };

/// Whether the current app lifecycle state is foreground for the reader.
bool get readerInForeground =>
    isReaderForegroundState(WidgetsBinding.instance.lifecycleState);
