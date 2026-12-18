import 'dart:io';

import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import 'wasm_backend_native.dart';
import 'wasm_backend_web.dart' show createPreviewWasmBackend;

WasmSourceBackend createWasmBackend({
  void Function(Source source, Uri book, Uri image)? onCover,
}) => Platform.environment.containsKey('FLUTTER_TEST')
    ? createPreviewWasmBackend()
    : NativeWasmBackend(onCover: onCover);
