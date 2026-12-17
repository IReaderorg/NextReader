/// Platform owner for durable grants, private storage and setup completion.
/// Never expose paths or permission tokens to the presentation layer.
abstract interface class OnboardingRepository {
  bool get canChooseFolder;
  bool get canSync;
  bool get canShareTranslations;

  /// Return a display name only after access is durable. Null means cancelled.
  /// On a failed attempt preserve the previous usable selection.
  Future<String?> chooseFolder();

  /// Use the app's private directory without deleting files in a chosen folder.
  Future<void> useAppStorage();

  /// Commit consent and completion together. No network requests at setup.
  Future<void> complete({
    required bool cloudSync,
    required bool shareTranslations,
  });
}

enum SetupStep { welcome, storage, privacy }

/// Enforces ordered setup, one pending platform call and explicit consent.
/// A failed write leaves the current step open so the user can retry.
final class Onboarding {
  Onboarding(this._repository);
  final OnboardingRepository _repository;
  SetupStep _step = SetupStep.welcome;
  bool _busy = false;
  bool _complete = false;
  String? _folder;
  bool cloudSync = false;
  bool shareTranslations = false;

  SetupStep get step => _step;
  String? get folder => _folder;
  bool get busy => _busy || _complete;

  void start() {
    if (!busy && _step == SetupStep.welcome) _step = SetupStep.storage;
  }

  void back() {
    if (busy || _step == SetupStep.welcome) return;
    _step = SetupStep.values[_step.index - 1];
  }

  void keepFolder() {
    if (!busy &&
        _step == SetupStep.storage &&
        _folder != null &&
        _repository.canChooseFolder) {
      _step = SetupStep.privacy;
    }
  }

  Future<bool> chooseFolder() => _run(SetupStep.storage, () async {
    if (!_repository.canChooseFolder) return false;
    final selected = (await _repository.chooseFolder())?.trim();
    if (selected == null || selected.isEmpty) return false;
    _folder = selected;
    _step = SetupStep.privacy;
    return true;
  });

  Future<bool> useAppStorage() => _run(SetupStep.storage, () async {
    await _repository.useAppStorage();
    _folder = null;
    _step = SetupStep.privacy;
    return true;
  });

  Future<bool> finish() => _run(SetupStep.privacy, () async {
    await _repository.complete(
      cloudSync: cloudSync && _repository.canSync,
      shareTranslations: shareTranslations && _repository.canShareTranslations,
    );
    _complete = true;
    return true;
  });

  Future<bool> _run(SetupStep expected, Future<bool> Function() action) async {
    if (busy || _step != expected) return false;
    _busy = true;
    try {
      return await action();
    } finally {
      _busy = false;
    }
  }
}
