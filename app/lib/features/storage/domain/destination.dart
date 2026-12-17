import 'dart:typed_data';

import '../../onboarding/domain/onboarding.dart';

abstract interface class BackupArchive {
  Future<Uint8List> backupBytes();
}

abstract interface class BackupDestination implements OnboardingRepository {
  bool get completed;
  String? get label;
  Future<void> write(Uint8List bytes);
}
