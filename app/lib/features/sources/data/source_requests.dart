part of 'wasm_backend_native.dart';

typedef _SourceLoad<T> = Future<T> Function(
  String directory,
  wire.WasmSourceSelection selection,
  String operationId,
  void Function() current,
);

/// Cancellation can reach the server before dispatch or after the operation
/// has already produced a session. Drop any returned session in the latter case.
mixin _SourceRequests {
  Future<String> _dir();
  Future<T> _withChallenge<T>(
    SourceOperation operation,
    Source source,
    Future<T> Function() run, {
    bool Function()? cancelled,
    bool translate = true,
  });
  Never _fail(SourceOperation operation, Object error, StackTrace stack);

  static final _session = Random.secure().nextInt(0x7fffffff);
  static int _sequence = 0;

  ({Future<T> result, Future<void> Function() cancel}) _request<T>(
    Source source,
    SourceOperation operation,
    _SourceLoad<T> load, {
    required Future<void> Function({
      required String dir,
      required wire.WasmSourceSelection selection,
      required String operationId,
    })
    stop,
    bool Function()? approved,
    bool interactive = false,
    Future<void> Function(T)? discard,
    SourceIssue? limit,
  }) {
    final id = 'request.$_session.${++_sequence}';
    final selection = wasmSelection(source);
    var stopped = false;
    String? pending;
    bool active() => !stopped && approved?.call() != false;
    void current() {
      if (!active()) throw const SourceFailure(SourceIssue.cancelled);
    }

    Future<T> run() async {
      try {
        final directory = await _dir();
        current();
        pending = directory;
        Future<T> read() => load(directory, selection, id, current);
        final result = interactive
            ? await _withChallenge(
                operation,
                source,
                read,
                cancelled: () => !active(),
                translate: false,
              )
            : await read();
        if (!active()) {
          if (discard != null) {
            try {
              await discard(result);
            } catch (_) {
              // Expiry and revocation also retire stale sessions.
            }
          }
          throw const SourceFailure(SourceIssue.cancelled);
        }
        return result;
      } on SourceFailure {
        rethrow;
      } catch (error, stack) {
        current();
        if (limit != null && error.toString() == 'source.limit') {
          throw SourceFailure(limit, operation: operation, cause: error);
        }
        _fail(operation, error, stack);
      } finally {
        pending = null;
      }
    }

    Future<void> cancel() async {
      if (stopped) return;
      stopped = true;
      final dir = pending;
      if (dir == null) return;
      try {
        await stop(dir: dir, selection: selection, operationId: id);
      } catch (_) {
        // The engine deadline still applies. Never present a late result.
      }
    }

    return (result: run(), cancel: cancel);
  }
}
