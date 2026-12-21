import '../../library/domain/library.dart';

enum WebDavIssue { invalid, failed, uncertain, expired, busy }

abstract interface class WebDavStore {
  Future<String> destination(String input, {required bool upload});

  Future<void> transfer({
    required String url,
    required String username,
    required String password,
    required bool approved,
    required bool upload,
    required Future<bool> Function(BackupReport) approveRestore,
    required void Function() restored,
  });
}
