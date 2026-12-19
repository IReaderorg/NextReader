import '../../onboarding/domain/onboarding.dart';

abstract interface class BackupArchive {
  /// Publishes a new archive, returning null when complete. Only Android
  /// receives a staging basename for the document provider handoff.
  Future<String?> backupToFolder({
    required String directory,
    required String name,
    required bool stageForAndroid,
  });
}

abstract interface class BackupDestination implements OnboardingRepository {
  bool get completed;
  String? get label;
  Future<void> write(BackupArchive archive);
}
