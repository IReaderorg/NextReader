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

/// Readback never carries a cookie, token or replacement credential.
typedef SourceRequestAccess = ({
  String origin,
  bool canWrite,
  bool canUseCookies,
  bool canUseToken,
  bool writes,
  bool cookies,
  bool hasToken,
});

abstract interface class SourceRequestControls implements SourceSessionControls {
  Future<List<SourceRequestAccess>> requestAccess(Source source);
  Future<List<SourceRequestAccess>> setRequestAccess(
    Source source, {
    required SourceRequestAccess reviewed,
    required bool writes,
    required bool cookies,
    required String bearer,
    required String refreshBearer,
    required bool removeToken,
    required bool consent,
    required bool Function() approved,
  });
  Future<void> revokeWebsiteAccess();
}

/// Optional, bounded artwork from the Rust host. Installed icons are local.
/// Missing, stale or unavailable artwork keeps the source monogram.
abstract interface class SourceArtwork {
  Future<Uint8List?> sourceIcon(Source source);
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry);
}

/// Package selection is explicit. Never infer a variant from origin or language.
abstract interface class VariantInstaller {
  Future<List<LocalWasmPreview>> inspectVariants(Uint8List bytes);
  Future<Source> installVariant(
    LocalWasmPreview preview, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  });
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
