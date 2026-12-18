import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../downloads/domain/source_covers.dart';
import 'data/source_http.dart';
import 'data/visibility_store.dart';
import 'data/wasm_backend_web.dart'
    if (dart.library.io) 'data/wasm_backend_io.dart'
    show createWasmBackend;
import 'domain/registry.dart';
import 'domain/source.dart';
import 'domain/wasm_backend.dart';

export 'data/source_pins_store.dart' show SourcePinsStore, sourcePins;

final SourceCovers sourceCovers = SourceCovers(
  (source, uri) => wasmBackend.fetchCover(source, uri),
);

final WasmSourceBackend wasmBackend = createWasmBackend(
  onCover: (source, book, image) => sourceCovers.remember(source, book, image),
);

/// Shared by Discover, Sources, Downloads, Migration, and Security.
/// Ships with zero hardcoded sources or repositories.
final sourceRegistry = SourceRegistry(
  wasmBackend,
  visibility: VisibilityPreferences(),
  actions: wasmBackend,
);

final OrderedCatalog catalog = wasmBackend;

Future<Uint8List?> pickWasmFile() async {
  final file = await FilePicker.pickFile(
    dialogTitle: 'Open Rust WASM source (.wasm)',
    type: FileType.custom,
    allowedExtensions: const ['wasm'],
  );
  if (file == null) return null;
  return readBounded(file.readAsByteStream(), maxWasmFileBytes);
}
