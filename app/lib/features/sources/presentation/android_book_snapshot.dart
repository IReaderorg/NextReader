import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../domain/public_book_page.dart';
import 'book_snapshot_session.dart';
import 'book_web_view.dart';

const _viewType = 'dev.nextreader.app/book_snapshot';

OpenBookWebView androidBookSnapshot(PublicBookPagePort port) => (target) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    throw BookSnapshotSession.unsupported;
  }
  return _AndroidSnapshot(port).open(target);
};

final class _AndroidSnapshot extends BookSnapshotSession {
  _AndroidSnapshot(super.port);

  Uint8List? _display;
  MethodChannel? _channel;

  @override
  bool accept(Uint8List display, List<String> paragraphs) {
    if (paragraphs.isNotEmpty ||
        display.isEmpty ||
        display.length > 2 * 1024 * 1024) {
      return false;
    }
    _display = display;
    return true;
  }

  @override
  Widget build(BuildContext context) =>
      AndroidView(viewType: _viewType, onPlatformViewCreated: _attach);

  Future<void> _attach(int id) async {
    if (retired) return;
    final display = _display;
    _display = null;
    if (display == null) {
      retire();
      return;
    }
    final channel = _channel = MethodChannel('$_viewType/$id');
    channel.setMethodCallHandler((_) async => retire());
    // Send only Rust's inert, escaped rendering. Never send the book URL,
    // original document, receipt or engine identity to the platform view.
    try {
      if (await channel.invokeMethod<bool>('show', display) != true) {
        retire();
      } else {
        presented();
      }
    } on Object {
      retire();
    }
  }

  @override
  Future<bool> current() async =>
      await _channel!.invokeMethod<bool>('current') == true;

  @override
  void release() {
    _display = null;
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      channel.setMethodCallHandler(null);
      channel.invokeMethod<void>('release').ignore();
    }
  }
}
