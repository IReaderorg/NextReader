import '../features/security/domain/app_lock.dart';
import 'engine.dart';
import 'generated/api.dart' as api;

final class RustLocalVerifier implements LocalVerifier {
  const RustLocalVerifier();
  @override
  Future<String> create(String secret) async {
    await ensureEngine();
    return api.createLockVerifier(secret: secret);
  }

  @override
  Future<bool> check(String secret, String verifier) async {
    await ensureEngine();
    return api.verifyLockSecret(secret: secret, verifier: verifier);
  }
}
