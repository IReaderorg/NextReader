import 'dart:typed_data';

import 'registry.dart';
import 'source.dart';
import 'webview_handoff.dart';

typedef SourceSetting = ({String key, String value});

/// Session controls expose neither raw cookie values nor cached content.
abstract interface class SourceSessionControls {
  Future<String> hostUserAgent();
  Future<void> clearSession(Source source, {required bool Function() approved});
}

/// Optional, bounded artwork from the Rust host. Installed icons are local.
/// Missing, stale or unavailable artwork keeps the source monogram.
abstract interface class SourceArtwork {
  Future<Uint8List?> sourceIcon(Source source);
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry);
}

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
  Future<List<SourceSetting>> getSettings(String sourceId);
  Future<void> setSetting(String sourceId, String key, String value);
  Future<void> mergeCookies(String sourceId, List<HarvestedCookie> cookies);
}
