import 'package:nextreader/features/onboarding/domain/onboarding.dart';

class SetupRepository implements OnboardingRepository {
  @override
  bool canChooseFolder = true;
  @override
  bool canSync = false;
  @override
  bool canShareTranslations = false;
  int pickers = 0;
  int privateChoices = 0;
  String? label;
  bool denied = false;
  bool failSave = false;
  final completed = <({bool sync, bool share})>[];

  @override
  Future<String?> chooseFolder() async {
    pickers++;
    if (denied) throw StateError('hidden-path');
    return label;
  }

  @override
  Future<void> useAppStorage() async {
    privateChoices++;
  }

  @override
  Future<void> complete({
    required bool cloudSync,
    required bool shareTranslations,
  }) async {
    if (failSave) throw StateError('hidden-diagnostic');
    completed.add((sync: cloudSync, share: shareTranslations));
  }
}
