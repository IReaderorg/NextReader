import 'dart:typed_data';

import '../domain/registry.dart';
import '../domain/source.dart';
import 'webview_handoff.dart';

/// Unified contract for external Rust WebAssembly source management and execution.
/// Native platforms delegate to `nextreader_source_host` (`wasmi`) via FFI;
/// the Chrome preview uses an empty in-memory stub with zero hardcoded sources.
abstract interface class WasmSourceBackend
    implements SourceRepository, WasmSourceActions, OrderedCatalog {
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url);
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes);
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  });
  Future<Source> installLocalWasm(
    Uint8List bytes, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  });
  Future<Uint8List> fetchCover(Source source, Uri image);
  Future<void> mergeCookies(String sourceId, List<HarvestedCookie> cookies);
}
