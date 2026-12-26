@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/video/presentation/video_document.dart';

@JS('document.createElement')
external _Frame _createElement(String name);

@JS('document.body.appendChild')
external void _append(JSObject element);

@JS('window.addEventListener')
external void _listen(String type, JSFunction callback);

@JS('window.removeEventListener')
external void _unlisten(String type, JSFunction callback);

extension type _Frame._(JSObject _) implements JSObject {
  external void setAttribute(String name, String value);
  external set srcdoc(String value);
  external _Window? get contentWindow;
  external void remove();
}

extension type _Window._(JSObject _) implements JSObject {
  external void postMessage(String data, String destination);
}

extension type _Event._(JSObject _) implements JSObject {
  external JSObject? get source;
  external JSAny? get data;
}

void main() {
  testWidgets('sandboxed personal player answers a timing request', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final html = playerDocument(tester.element(find.byType(Scaffold)), null);
    // Flutter's test binding does not composite HTML platform views. Run
    // the real decoder in an isolated frame, with the same sandbox policy.
    final reply = await tester.runAsync(() async {
      final result = Completer<List<String>>();
      final frame = _createElement('iframe')
        ..setAttribute('sandbox', 'allow-scripts')
        ..setAttribute('referrerpolicy', 'no-referrer')
        ..srcdoc = html;
      final received = <String>[];
      void message(_Event event) {
        final sender = frame.contentWindow;
        final data = event.data;
        if (result.isCompleted ||
            sender == null ||
            !sender.strictEquals(event.source).toDart ||
            data == null ||
            !data.isA<JSString>()) {
          return;
        }
        final text = (data as JSString).toDart;
        if (text == 'nextreader.ready') {
          sender.postMessage(
            '{"action":"embedded","value":{"id":1,"slot":-2}}',
            '*',
          );
        } else if (text == 'nextreader.text:1:end') {
          result.complete(received);
        } else if (text.startsWith('nextreader.text:1:')) {
          received.add(text);
        }
      }

      final listener = message.toJS;
      _listen('message', listener);
      try {
        _append(frame);
        return await result.future.timeout(const Duration(seconds: 5));
      } finally {
        _unlisten('message', listener);
        frame.remove();
      }
    });
    expect(reply, ['nextreader.text:1:[0,0]']);
  });
}
