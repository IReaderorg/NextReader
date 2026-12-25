import 'dart:js_interop';

import 'package:flutter/widgets.dart';

@JS('window')
external _Window get _window;

extension type _Window._(JSObject _) implements JSObject {
  external void addEventListener(String type, JSFunction callback);
  external void removeEventListener(String type, JSFunction callback);
  external void postMessage(String data, String destination);
}

extension type _Frame._(JSObject _) implements JSObject {
  external void setAttribute(String name, String value);
  external set srcdoc(String value);
  external _Window? get contentWindow;
}

extension type _Message._(JSObject _) implements JSObject {
  external JSObject? get source;
  external JSAny? get data;
}

class PlatformVideoSurface extends StatefulWidget {
  const PlatformVideoSurface({
    super.key,
    required this.document,
    required this.label,
    required this.onReady,
    required this.onItem,
    required this.onSeek,
    required this.onText,
    required this.onStatus,
    required this.onUnavailable,
  });

  final String document;
  final String label;
  final ValueChanged<Future<void> Function(String)> onReady;
  final VoidCallback onItem;
  final ValueChanged<int> onSeek;
  final ValueChanged<String> onText;
  final ValueChanged<int> onStatus;
  final VoidCallback onUnavailable;

  @override
  State<PlatformVideoSurface> createState() => _PlatformVideoSurfaceState();
}

class _PlatformVideoSurfaceState extends State<PlatformVideoSurface> {
  _Frame? _frame;
  late final JSFunction _listener = _message.toJS;

  @override
  void initState() {
    super.initState();
    _window.addEventListener('message', _listener);
  }

  void _message(_Message event) {
    final sender = _frame?.contentWindow;
    if (!mounted || sender == null || event.source != sender) return;
    final data = event.data;
    if (data == null || !data.isA<JSString>()) return;
    final message = (data as JSString).toDart;
    const text = 'nextreader.text:';
    if (message.startsWith(text)) {
      widget.onText(message.substring(text.length));
      return;
    }
    const status = 'nextreader.status:';
    if (message.startsWith(status)) {
      final code = int.tryParse(message.substring(status.length));
      if (code != null) widget.onStatus(code);
      return;
    }
    const prefix = 'nextreader.seek:';
    if (message.startsWith(prefix)) {
      final index = int.tryParse(message.substring(prefix.length));
      if (index != null) widget.onSeek(index);
      return;
    }
    switch (message) {
      case 'nextreader.ready':
        widget.onReady(_send);
      case 'nextreader.item':
        widget.onItem();
      case 'nextreader.unavailable':
        widget.onUnavailable();
    }
  }

  Future<void> _send(String command) async {
    // The sandboxed child has an opaque origin. Address only its own window.
    _frame?.contentWindow?.postMessage(command, '*');
  }

  void _create(Object element) {
    final frame = _Frame._(element as JSObject);
    _frame = frame;
    frame
      ..setAttribute('title', widget.label)
      ..setAttribute('sandbox', 'allow-scripts')
      ..setAttribute('allow', 'fullscreen')
      ..setAttribute('allowfullscreen', '')
      ..setAttribute('referrerpolicy', 'no-referrer')
      ..setAttribute('style', 'display:block;width:100%;height:100%;border:0')
      ..srcdoc = widget.document;
  }

  @override
  void dispose() {
    _window.removeEventListener('message', _listener);
    _frame = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    tagName: 'iframe',
    onElementCreated: _create,
  );
}
