import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:material_ui/material_ui.dart'
    show AppLifecycleState, WidgetsBinding;

/// Overrides `kIsWeb` for reader lifecycle checks in widget tests.
@visibleForTesting
set debugReaderIsWeb(bool? value) {}

/// Whether [state] counts as active for reader actions and chapter loading.
///
/// Losing window focus or temporarily backgrounding the app never cancels an
/// in-flight book or chapter load; only app shutdown (`detached`) stops work.
bool isReaderForegroundState(AppLifecycleState? state, {bool? isWeb}) =>
    state != AppLifecycleState.detached;

/// Whether the current app lifecycle state is foreground for the reader.
bool get readerInForeground =>
    isReaderForegroundState(WidgetsBinding.instance.lifecycleState);
