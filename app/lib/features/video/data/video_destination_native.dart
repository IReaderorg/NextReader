import 'dart:io';

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../platform/display.dart';
import '../../sources/domain/source_video.dart';
import '../domain/video_destination.dart';

VideoDestinationClient? createVideoDestinations() =>
    Platform.isAndroid || Platform.isWindows ? const _NativeClient() : null;

Never _fail(Object error, StackTrace stack) {
  if (error is DestinationFailure) Error.throwWithStackTrace(error, stack);
  final issue = switch (error.toString()) {
    'video.invalid' => DestinationIssue.invalid,
    'video.expired' => DestinationIssue.expired,
    'video.permission' => DestinationIssue.permission,
    'video.unsupported' => DestinationIssue.unsupported,
    'video.busy' || 'video.limit' => DestinationIssue.busy,
    'video.network' => DestinationIssue.network,
    _ => DestinationIssue.unavailable,
  };
  Error.throwWithStackTrace(DestinationFailure(issue, error), stack);
}

final class _NativeClient implements VideoDestinationClient {
  const _NativeClient();

  @override
  bool get windows => Platform.isWindows;

  @override
  Future<VideoDestination> open({
    required PlaybackLease lease,
    required bool audioOnly,
    required int positionMs,
    required bool Function() approved,
    String? deviceUrl,
  }) async {
    const denied = DestinationFailure(
      DestinationIssue.permission,
      'video.permission',
    );
    _NativeDestination? destination;
    try {
      await ensureEngine();
      if (!approved()) throw denied;
      final handle = deviceUrl == null
          ? await api.videoExternal(
              ticket: lease.address,
              positionMs: positionMs,
              approved: true,
            )
          : await api.videoCast(
              ticket: lease.address,
              deviceUrl: deviceUrl,
              positionMs: positionMs,
              approved: true,
            );
      destination = _NativeDestination(handle, lease);
      if (!approved()) throw denied;
      if (deviceUrl == null &&
          !await DeviceDisplay.openMediaPlayer(handle, audioOnly: audioOnly)) {
        throw const DestinationFailure(DestinationIssue.player, 'video.player');
      }
      if (!approved()) throw denied;
      return destination;
    } catch (error, stack) {
      // Dismissal can race both the engine request and the native chooser.
      await destination?.close();
      _fail(error, stack);
    }
  }
}

final class _NativeDestination implements VideoDestination {
  _NativeDestination(this._handle, this._lease);
  final PlaybackLease _lease;
  String? _handle;
  Future<void>? _closing;

  @override
  Future<void> ensureActive() => _command('active');

  @override
  Future<void> setPlaying(bool playing) => _command(playing ? 'play' : 'pause');

  Future<void> _command(String action) async {
    final handle = _handle;
    if (handle == null) {
      throw const DestinationFailure(DestinationIssue.expired, 'video.expired');
    }
    try {
      await api.videoDestinationControl(
        handle: handle,
        action: action,
        positionMs: 0,
      );
    } catch (error, stack) {
      _fail(error, stack);
    }
  }

  @override
  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    final handle = _handle;
    _handle = null;
    if (handle == null) return;
    try {
      await api.videoDestinationRevoke(handle: handle);
    } catch (error, stack) {
      // The parent owns every destination. Retire it if revocation itself fails.
      try {
        await _lease.close();
      } on PlaybackFailure {
        // The player also awaits the same close and reports parent failures.
      }
      _fail(error, stack);
    }
  }
}
