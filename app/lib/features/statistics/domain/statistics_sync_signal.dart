import 'dart:async';

final _controller = StreamController<void>.broadcast();

/// Emits whenever cloud profile or leaderboard sync updates local reading
/// totals so open Statistics views refresh immediately.
Stream<void> get statisticsSyncEvents => _controller.stream;

void notifyStatisticsSynced() {
  if (!_controller.isClosed) _controller.add(null);
}
