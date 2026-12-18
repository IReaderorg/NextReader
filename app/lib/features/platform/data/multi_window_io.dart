import 'dart:io';

import '../domain/platform_settings.dart';

MultiWindowOpener createMultiWindowOpener() => const _NativeMultiWindowOpener();

final class _NativeMultiWindowOpener implements MultiWindowOpener {
  const _NativeMultiWindowOpener();

  @override
  bool get supported =>
      Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  Future<bool> openBookWindow({required int bookId, int? chapter}) async {
    if (!supported) return false;
    try {
      final args = <String>[
        '--book',
        '$bookId',
        if (chapter != null && chapter >= 0) ...['--chapter', '$chapter'],
      ];
      await Process.start(
        Platform.resolvedExecutable,
        args,
        mode: ProcessStartMode.detached,
      );
      return true;
    } catch (_) {
      return false;
    }
  }
}
