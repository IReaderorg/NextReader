import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../features/storage/domain/destination.dart'
    show BackupScheduleUnconfirmed;

enum DeviceBackupState { off, active, full, interrupted }

typedef DeviceBackupPlan = ({int hours, int maximum, bool covers});
typedef DeviceBackupRetention = ({int days, int mib});
typedef DeviceBackupStatus = ({
  DeviceBackupState state,
  int saved,
  DeviceBackupPlan? plan,
  bool retentionSupported,
  int? trackedBytes,
  DeviceBackupRetention? retention,
});

final platformBackupSchedule = PlatformBackupSchedule._();

/// Android owns the destination and durable consent. The platform channel
/// never receives a directory, account, book or saved privacy credential.
final class PlatformBackupSchedule extends ChangeNotifier {
  PlatformBackupSchedule._();
  static const _channel = MethodChannel('dev.nextreader.app/folders');
  bool get supportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  int _restores = 0;

  Future<DeviceBackupStatus?> status() async {
    if (!supportedPlatform) return null;
    final Map<String, Object?>? values;
    try {
      values = await _channel.invokeMapMethod<String, Object?>(
        'backupSchedule',
      );
    } on MissingPluginException {
      return null;
    }
    if (values == null) return null;
    final state = DeviceBackupState.values.byName(values['state']! as String);
    return (
      state: state,
      saved: values['saved'] as int? ?? 0,
      retentionSupported: values['retentionSupported'] == true,
      trackedBytes: values['trackedBytes'] as int?,
      retention: values['rolling'] == true
          ? (days: values['days']! as int, mib: values['mib']! as int)
          : null,
      plan: state == DeviceBackupState.active || state == DeviceBackupState.full
          ? (
              hours: values['hours']! as int,
              maximum: values['maximum']! as int,
              covers: values['covers']! as bool,
            )
          : null,
    );
  }

  Future<void> approve(
    DeviceBackupPlan plan, {
    DeviceBackupRetention? retention,
  }) async {
    if (!supportedPlatform || _restores != 0) {
      throw StateError('backup.unavailable');
    }
    final granted = await _channel.invokeMethod<bool>('approveBackups', {
      'consent': true,
      'destination': 'primaryDownloadsV1',
      'hours': plan.hours,
      'maximum': plan.maximum,
      'covers': plan.covers,
      if (retention != null) ...{
        'rolling': true,
        'trashConsent': true,
        'days': retention.days,
        'mib': retention.mib,
      },
    });
    if (granted != true) throw StateError('backup.unavailable');
  }

  /// Manual Stop withdraws only the scheduled export. Never fall back to
  /// the broader lock and restore operation on an older platform adapter.
  Future<void> stop() => _withdraw('stopBackups');

  /// Privacy changes and restores must also retire library update grants.
  Future<void> revoke() => _withdraw('revokeBackups');

  Future<void> _withdraw(String method) async {
    if (!supportedPlatform) return;
    if (await _channel.invokeMethod<bool>(method) != true) {
      throw StateError('backup.unavailable');
    }
    notifyListeners();
  }

  /// Guard the interval between withdrawal and the Rust merge, including
  /// restore attempts that fail due to a changed preview.
  Future<T> duringRestore<T>(Future<T> Function() apply) async {
    if (!supportedPlatform) return apply();
    _restores++;
    try {
      try {
        await revoke();
      } catch (error, stack) {
        Error.throwWithStackTrace(BackupScheduleUnconfirmed(error), stack);
      }
      return await apply();
    } finally {
      _restores--;
    }
  }
}
