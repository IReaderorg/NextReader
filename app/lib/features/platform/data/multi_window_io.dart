import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

import '../domain/deep_links.dart';
import '../domain/platform_settings.dart';

MultiWindowOpener createMultiWindowOpener() => const _NativeMultiWindowOpener();

final class _NativeMultiWindowOpener implements MultiWindowOpener {
  const _NativeMultiWindowOpener();

  @override
  bool get supported => switch (defaultTargetPlatform) {
    TargetPlatform.windows => Platform.isWindows,
    TargetPlatform.linux => Platform.isLinux,
    TargetPlatform.macOS => Platform.isMacOS,
    _ => false,
  };

  @override
  Future<bool> openBookWindow({required int bookId, int? chapter}) async {
    if (!supported) return false;
    try {
      final args = AppDeepLink.buildWindowArguments(
        bookId: bookId,
        chapter: chapter,
      );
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
