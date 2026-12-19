import '../../../bridge/engine.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import 'wasm_backend_native.dart';
import 'wasm_backend_web.dart' show createPreviewWasmBackend;

WasmSourceBackend createWasmBackend({
  void Function(Source source, Uri book, Uri image)? onCover,
  void Function(String sourceId)? onSessionChanged,
}) => useTestStores
    ? createPreviewWasmBackend()
    : NativeWasmBackend(onCover: onCover, onSessionChanged: onSessionChanged);
