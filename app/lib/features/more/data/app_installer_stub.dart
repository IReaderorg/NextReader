import '../domain/app_updates.dart';

final class PlatformAppInstaller implements AppInstaller {
  const PlatformAppInstaller();

  @override
  InstallTarget get target => InstallTarget.external;

  @override
  Future<String> installedVersion(String fallback) async => fallback;

  @override
  Future<bool> canInstallPackages() async => true;

  @override
  Future<void> pruneStalePackages(String installed) async {}

  @override
  UpdateTransfer start({required String installed, required String version}) =>
      throw PackageIssue.unsupported;

  @override
  Future<void> openSettings() async => throw PackageIssue.unsupported;
}
