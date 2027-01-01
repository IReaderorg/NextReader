typedef StableRelease = ({String version, String notes, bool updateAvailable});

typedef _ParsedVersion = ({int major, int minor, int patch, List<String> pre});

final _semverPattern = RegExp(
  r'^[vV]?(\d+)\.(\d+)\.(\d+)(?:\.\d+)?(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$',
);

_ParsedVersion? _parseAppVersion(String raw) {
  final match = _semverPattern.firstMatch(raw.trim());
  if (match == null) return null;
  final major = int.tryParse(match.group(1)!);
  final minor = int.tryParse(match.group(2)!);
  final patch = int.tryParse(match.group(3)!);
  if (major == null || minor == null || patch == null) return null;
  final preRaw = match.group(4);
  return (
    major: major,
    minor: minor,
    patch: patch,
    pre: preRaw == null || preRaw.isEmpty ? const [] : preRaw.split('.'),
  );
}

/// Compares two application version strings using SemVer precedence
/// (ignoring build metadata and optional fourth numeric build component).
/// Returns negative if [a] < [b], 0 if equal, positive if [a] > [b],
/// or null if either string cannot be parsed.
int? compareAppVersions(String a, String b) {
  final left = _parseAppVersion(a);
  final right = _parseAppVersion(b);
  if (left == null || right == null) return null;
  if (left.major != right.major) return left.major.compareTo(right.major);
  if (left.minor != right.minor) return left.minor.compareTo(right.minor);
  if (left.patch != right.patch) return left.patch.compareTo(right.patch);
  if (left.pre.isEmpty && right.pre.isEmpty) return 0;
  if (left.pre.isEmpty) return 1;
  if (right.pre.isEmpty) return -1;
  final count = left.pre.length < right.pre.length
      ? left.pre.length
      : right.pre.length;
  for (var i = 0; i < count; i++) {
    final l = left.pre[i];
    final r = right.pre[i];
    if (l == r) continue;
    final lNum = int.tryParse(l);
    final rNum = int.tryParse(r);
    if (lNum != null && rNum != null) return lNum.compareTo(rNum);
    if (lNum != null) return -1;
    if (rNum != null) return 1;
    return l.compareTo(r);
  }
  return left.pre.length.compareTo(right.pre.length);
}

/// Returns true only when [candidate] has strictly higher precedence than
/// [installed].
bool isNewerAppVersion({required String installed, required String candidate}) {
  final order = compareAppVersions(candidate, installed);
  return order != null && order > 0;
}

/// Resolves the effective installed version from the native manifest and the
/// compiled Dart fallback, preventing stale local build manifests (e.g. 0.1.0)
/// from falsely triggering updates for an already current build.
String resolveInstalledAppVersion(String? nativeVersion, String fallback) {
  final native = nativeVersion?.trim() ?? '';
  final compiled = fallback.trim();
  if (native.isEmpty) return compiled;
  if (compiled.isEmpty) return native;
  final order = compareAppVersions(compiled, native);
  if (order != null && order > 0) return compiled;
  return native;
}

typedef UpdateProgress = ({int receivedBytes, int? totalBytes, bool cached});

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
  Future<bool> canInstallPackages();
  Future<void> pruneStalePackages(String installed);
  UpdateTransfer start({required String installed, required String version});
  Future<void> openSettings();
}

/// One explicitly requested download. Installation is a second user action.
abstract interface class UpdateTransfer {
  Future<void> get verified;
  Stream<UpdateProgress> get progress;
  UpdateProgress? get latestProgress;

  /// A new portable directory or null when Android opened its system prompt.
  Future<String?> install({required bool Function() isCurrent});
  Future<void> discard();
}

abstract interface class AppUpdates {
  Future<StableRelease> check(String installed, {required bool approved});
}
