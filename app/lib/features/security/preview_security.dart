import '../../bridge/local_verifier.dart';
import '../../platform/secure_vault.dart';
import '../sources/source_services.dart' show sourceRegistry;
import 'data/privacy_store.dart';
import 'domain/app_lock.dart';
import 'security_controller.dart';

/// Server-backed security controller for the web UI (`nextreader-server`).
/// Uses the real Rust Argon2id verifier and server-persisted vault; device
/// biometrics and OS screenshot protection are unavailable in a browser.
SecurityController createSecurity() => SecurityController(
  AppLock(
    PrivacyStore(PlatformVault('nextreader_lock')),
    const RustLocalVerifier(),
  ),
  protect: (_) async => false,
  authenticate: (_) async => false,
  supportsDevice: () async => false,
  restrictAdult: sourceRegistry.restrictAdult,
);
