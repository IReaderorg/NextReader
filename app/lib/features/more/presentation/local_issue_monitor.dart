import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../library/domain/library_diagnostics.dart';

/// Observes only the category of a failure. The original handler still owns
/// the exception and the decision about whether it can be handled.
final class LocalIssueMonitor with WidgetsBindingObserver {
  LocalIssueMonitor(this._allowed);

  final bool Function() _allowed;
  LocalIssueStore? _store;
  StreamSubscription<LocalIssueCounts>? _changes;
  LocalIssueCounts? _counts;
  int _epoch = 0;
  int _framework = 0, _async = 0, _memory = 0;
  bool _sending = false;
  Timer? _timer;
  VoidCallback? _detach;

  void bind(Object library) {
    final store = library is LocalIssueStore && _allowed() ? library : null;
    if (identical(store, _store)) return;
    resetSession();
    if (store == null) return;
    _store = store;
    _changes = store.issueChanges.listen(_replace);
    // Keep an optional, existing-profile read off the initial shelf frame.
    final epoch = _epoch;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_epoch == epoch && _allowed()) unawaited(_load(store, epoch));
    });
  }

  Future<void> _load(LocalIssueStore store, int epoch) async {
    try {
      final result = await store.issueCounts();
      if (epoch == _epoch && _allowed()) _replace(result);
    } catch (_) {
      // An absent or older profile must not prevent ordinary reading.
    }
  }

  void _replace(LocalIssueCounts counts) {
    _reset();
    if (!counts.enabled || !_allowed()) {
      _detach?.call();
      _detach = null;
      return;
    }
    _counts = counts;
    if (_detach != null) return;
    final binding = WidgetsBinding.instance;
    final dispatcher = binding.platformDispatcher;
    final onFramework = FlutterError.onError;
    final onAsync = dispatcher.onError;
    void framework(FlutterErrorDetails details) {
      if (!details.silent) _queue(framework: true);
      onFramework?.call(details);
    }
    bool asynchronous(Object error, StackTrace stack) {
      _queue(asynchronous: true);
      return onAsync?.call(error, stack) ?? false;
    }
    FlutterError.onError = framework;
    dispatcher.onError = asynchronous;
    binding.addObserver(this);
    _detach = () {
      if (FlutterError.onError == framework) FlutterError.onError = onFramework;
      if (dispatcher.onError == asynchronous) dispatcher.onError = onAsync;
      binding.removeObserver(this);
    };
  }

  @override
  void didHaveMemoryPressure() => _queue(memory: true);

  void _queue({bool framework = false, bool asynchronous = false, bool memory = false}) {
    if (_counts == null || !_allowed() ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    if (framework && _framework < 255) _framework++;
    if (asynchronous && _async < 255) _async++;
    if (memory && _memory < 255) _memory++;
    // Never call a bridge from an exception handler or write per frame.
    if (!_sending) _timer ??= Timer(const Duration(seconds: 1), _flush);
  }

  Future<void> _flush() async {
    _timer = null;
    final store = _store;
    final before = _counts;
    if (store == null || before == null || !_allowed()) return;
    final epoch = _epoch;
    final deltas = (_framework, _async, _memory);
    _framework = _async = _memory = 0;
    _sending = true;
    try {
      final saved = await store.issueCounts(
        action: 'record',
        expected: before,
        framework: deltas.$1,
        asynchronous: deltas.$2,
        memory: deltas.$3,
      );
      if (_epoch == epoch) _counts = saved;
    } catch (issue) {
      if (_epoch != epoch) return;
      // Do not retry a batch across a clear or opt-out in another window.
      if (issue == LocalIssueProblem.stale) {
        _reset();
        await _load(store, _epoch);
      }
    } finally {
      if (_epoch == epoch) {
        _sending = false;
        if (_framework + _async + _memory > 0) _queue();
      }
    }
  }

  void _reset() {
    _epoch++;
    _timer?.cancel();
    _timer = null;
    _sending = false;
    _framework = _async = _memory = 0;
    _counts = null;
  }

  void resetSession() {
    _reset();
    _detach?.call();
    _detach = null;
    unawaited(_changes?.cancel());
    _changes = null;
    _store = null;
  }

  void dispose() => resetSession();
}
