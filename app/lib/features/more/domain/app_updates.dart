typedef StableRelease = ({String version, String notes, bool updateAvailable});

enum ReleaseIssue { consent, version, missing, limited, network, response }

enum InstallTarget { android, windows, ios, external }

enum PackageIssue {
  network,
  limited,
  missing,
  signature,
  incompatible,
  busy,
  storage,
  exists,
  permission,
  unsupported,
  installer,
  cancelled,
  dismissed,
}

abstract interface class AppInstaller {
  InstallTarget get target;
  Future<String> installedVersion(String fallback);
  UpdateTransfer start({required String installed, required String version});
  Future<void> openSettings();
}

/// One explicitly requested download. Installation is a second user action.
abstract interface class UpdateTransfer {
  Future<void> get verified;

  /// A new portable directory or null when Android opened its system prompt.
  Future<String?> install({required bool Function() isCurrent});
  Future<void> discard();
}

abstract interface class AppUpdates {
  Future<StableRelease> check(String installed, {required bool approved});
}
