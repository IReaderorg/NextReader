import '../../onboarding/domain/onboarding.dart';

/// All bytes reached the destination writer. A copy may already exist.
final class BackupWriteUnconfirmed implements Exception {
  const BackupWriteUnconfirmed(this.cause);

  final Object cause;
}

/// A restore cannot start until Android confirms the schedule has stopped.
final class BackupScheduleUnconfirmed implements Exception {
  const BackupScheduleUnconfirmed(this.cause);

  final Object cause;
}

abstract interface class BackupArchive {
  /// Publishes a new archive, returning null when complete. Only Android
  /// receives a staging basename for the document provider handoff.
  Future<String?> backupToFolder({
    required String directory,
    required String name,
    required bool stageForAndroid,
    bool Function()? stillApproved,
  });
}

abstract interface class BackupDestination implements OnboardingRepository {
  bool get completed;
  String? get label;

  /// A pending manual export can be revoked until the destination takes over.
  Future<void> write(BackupArchive archive, {bool Function()? stillApproved});
}
