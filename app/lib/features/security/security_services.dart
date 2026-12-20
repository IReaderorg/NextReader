import '../../bridge/local_verifier.dart';
import '../../platform/backup_schedule.dart';
import '../../platform/display.dart';
import '../../platform/secure_vault.dart';
import '../sources/source_services.dart' show sourceRegistry;
import 'data/device_auth.dart';
import 'data/privacy_store.dart';
import 'domain/app_lock.dart';
import 'security_controller.dart';

SecurityController createSecurity() {
  const device = DeviceAuth();
  return SecurityController(
    AppLock(
      PrivacyStore(
        PlatformVault('nextreader_lock'),
        revokeBackups: platformBackupSchedule.revoke,
      ),
      const RustLocalVerifier(),
    ),
    protect: DeviceDisplay.secureScreen,
    authenticate: device.authenticate,
    supportsDevice: device.supported,
    restrictAdult: sourceRegistry.restrictAdult,
  );
}
