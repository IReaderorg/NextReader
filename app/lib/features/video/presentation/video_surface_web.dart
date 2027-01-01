import 'dart:js_interop';

import 'package:flutter/widgets.dart';

@JS('window')
external _Window get _window;

@JS('document.hasFocus')
external bool hasVideoDocumentFocus();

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
    required this.onProgress,
    required this.onText,
    required this.onStatus,
    required this.onUnavailable,
    this.address,
    this.format,
    this.resumeMs = 0,
    this.httpHeaders = const <String, String>{},
    this.hardwareDecoding = true,
    this.preferWebView = false,
    this.passThroughPointers = false,
    this.onAction,
  });

  final String document;
  final String? address;
  final String? format;
  final int resumeMs;
  final Map<String, String> httpHeaders;
  final bool hardwareDecoding;
  final bool preferWebView;
  final String label;
  final ValueChanged<Future<void> Function(String)> onReady;
  final VoidCallback onItem;
  final ValueChanged<int> onSeek;
  final ValueChanged<String> onProgress;
  final ValueChanged<String> onText;
  final ValueChanged<int> onStatus;
  final VoidCallback onUnavailable;
  final bool passThroughPointers;
  final ValueChanged<String>? onAction;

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
    // The sandboxed WindowProxy rejects Dart's object dispatch lookup.
    // Compare the actual JavaScript window references without reading either.
    if (!mounted ||
        sender == null ||
        !sender.strictEquals(event.source).toDart) {
      return;
    }
    final data = event.data;
    if (data == null || !data.isA<JSString>()) return;
    final message = (data as JSString).toDart;
    const action = 'omnira.action:';
    if (message.startsWith(action) && message.length <= action.length + 16) {
      widget.onAction?.call(message.substring(action.length));
      return;
    }
    const progress = 'omnira.progress:';
    if (message.startsWith(progress)) {
      if (message.length <= progress.length + 47) {
        widget.onProgress(message.substring(progress.length));
      }
      return;
    }
    const text = 'omnira.text:';
    if (message.startsWith(text)) {
      widget.onText(message.substring(text.length));
      return;
    }
    const status = 'omnira.status:';
    if (message.startsWith(status)) {
      final code = int.tryParse(message.substring(status.length));
      if (code != null) widget.onStatus(code);
      return;
    }
    const prefix = 'omnira.seek:';
    if (message.startsWith(prefix)) {
      final index = int.tryParse(message.substring(prefix.length));
      if (index != null) widget.onSeek(index);
      return;
    }
    switch (message) {
      case 'omnira.ready':
        widget.onReady(_send);
      case 'omnira.item':
        widget.onItem();
      case 'omnira.unavailable':
        widget.onUnavailable();
    }
  }

  Future<void> _send(String command) async {
    // The sandboxed child has an opaque origin. Address only its own window.
    _frame?.contentWindow?.postMessage(command, '*');
  }

  bool _interactive = true;

  void _updateFrame() {
    // The browser routes pointer events directly to an iframe even when a
    // Flutter modal sheet or Flutter MX overlay is painted on top.
    final events = _interactive && !widget.passThroughPointers
        ? 'auto'
        : 'none';
    _frame?.setAttribute(
      'style',
      'display:block;width:100%;height:100%;border:0;pointer-events:$events',
    );
    _frame?.setAttribute(
      'tabindex',
      _interactive && !widget.passThroughPointers ? '0' : '-1',
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = ModalRoute.isCurrentOf(context) ?? true;
    if (active == _interactive) return;
    _interactive = active;
    _updateFrame();
  }

  @override
  void didUpdateWidget(PlatformVideoSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.label != oldWidget.label) {
      _frame?.setAttribute('title', widget.label);
    }
    if (widget.passThroughPointers != oldWidget.passThroughPointers) {
      _updateFrame();
    }
  }

  void _create(Object element) {
    if (!mounted) return;
    final frame = _Frame._(element as JSObject);
    _frame = frame;
    frame
      ..setAttribute('title', widget.label)
      ..setAttribute('sandbox', 'allow-scripts')
      ..setAttribute('allow', 'autoplay *; fullscreen *')
      ..setAttribute('allowfullscreen', '')
      ..setAttribute('referrerpolicy', 'no-referrer')
      ..srcdoc = widget.document;
    _updateFrame();
  }

  @override
  void dispose() {
    _window.removeEventListener('message', _listener);
    _frame = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      HtmlElementView.fromTagName(tagName: 'iframe', onElementCreated: _create);
}
