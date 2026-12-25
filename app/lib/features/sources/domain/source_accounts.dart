import 'source.dart';
import 'wasm_backend.dart' show SourceRequestAccess;

typedef SourceAccountInfo = ({
  String review,
  String clientId,
  List<String> scopes,
  bool connected,
  bool canRenew,
});

/// Only the temporary user code and the official page may be shown. The
/// opaque attempt is private to this flow. Device credentials stay in Rust.
typedef SourceAccountPrompt = ({
  String attempt,
  String code,
  Uri website,
  int waitSeconds,
  int expiresSeconds,
});
typedef SourceAccountResult = ({bool connected, int waitSeconds});

abstract interface class SourceAccounts {
  Future<SourceAccountPrompt> beginSignIn(
    Source source,
    SourceRequestAccess row, {
    required bool allowRenewal,
    required bool Function() approved,
  });
  Future<SourceAccountResult> finishSignIn(
    Source source,
    SourceRequestAccess row,
    String attempt, {
    required bool Function() approved,
  });
  Future<void> cancelSignIn(Source source, String attempt);
  Future<void> renewSignIn(
    Source source,
    SourceRequestAccess row, {
    required bool Function() approved,
  });
  Future<void> forgetSignIn(
    Source source,
    SourceRequestAccess row, {
    required bool Function() approved,
  });
}
