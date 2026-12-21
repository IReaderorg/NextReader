typedef StableRelease = ({String version, String notes, bool updateAvailable});

enum ReleaseIssue { consent, version, missing, limited, network, response }

abstract interface class AppUpdates {
  Future<StableRelease> check(String installed, {required bool approved});
}
