import 'dart:typed_data';

import '../../bridge/picked_file.dart' show pickSourceStream;
import '../downloads/domain/source_covers.dart';
import 'data/source_http.dart';
import 'data/visibility_store.dart';
import 'data/wasm_backend_web.dart'
    if (dart.library.io) 'data/wasm_backend_io.dart'
    show createWasmBackend;
import 'domain/registry.dart';
import 'domain/source.dart';
import 'domain/wasm_backend.dart';
import 'webview_challenge.dart' show challengeNavigatorKey, sourceSiteLabels;

export '../../shared/data/external_browser.dart' show openExternalBrowser;
export 'data/source_pins_store.dart' show SourcePinsStore, sourcePins;

final SourceCovers sourceCovers = SourceCovers(
  (source, uri) => wasmBackend.fetchCover(source, uri),
);

final WasmSourceBackend wasmBackend = createWasmBackend(
  siteLabels: () {
    final context = challengeNavigatorKey.currentState?.context;
    return context == null ? null : sourceSiteLabels(context);
  },
  onCover: (source, book, image) => sourceCovers.remember(source, book, image),
  onSessionChanged: (id) {
    final entry = sourceRegistry.find(id);
    if (entry != null) sourceCovers.sessionChanged(entry.source);
  },
);

/// Shared by Discover, Sources, Downloads, Migration, and Security.
/// Ships with zero hardcoded sources or repositories.
final sourceRegistry = SourceRegistry(
  wasmBackend,
  visibility: VisibilityPreferences(),
  actions: wasmBackend,
);

final OrderedCatalog catalog = wasmBackend;

Future<void> revokeTemporarySourceAccess({bool preservePrompt = false}) async {
  final Object backend = wasmBackend;
  if (backend is SourceRequestControls) {
    await backend.revokeWebsiteAccess(preservePrompt: preservePrompt);
  }
}

Future<Uint8List?> pickWasmFile() async {
  final stream = await pickSourceStream();
  if (stream == null) return null;
  return readBounded(stream, maxWasmFileBytes);
}
