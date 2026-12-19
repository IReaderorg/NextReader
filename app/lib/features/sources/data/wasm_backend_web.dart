import 'dart:typed_data';

import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../domain/webview_handoff.dart';
import 'wasm_backend_native.dart';

/// The web build runs WASM sources in the Rust engine hosted by
/// nextreader-server and reaches them through JSON RPC.
WasmSourceBackend createWasmBackend({
  void Function(Source source, Uri book, Uri image)? onCover,
  void Function(String sourceId)? onSessionChanged,
}) => NativeWasmBackend(onCover: onCover, onSessionChanged: onSessionChanged);

WasmSourceBackend createPreviewWasmBackend() => _WebPreviewWasmBackend();

/// Browser preview backend: keeps zero hardcoded sources and reports clearly
/// that native `.wasm` source execution requires Android, Windows, iOS, macOS, or Linux.
final class _WebPreviewWasmBackend implements WasmSourceBackend {
  List<InstalledSource> _entries = const [];

  @override
  Future<List<InstalledSource>> load() async => _entries;

  @override
  Future<void> save(List<InstalledSource> entries) async {
    _entries = List.unmodifiable(entries);
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    _entries = [
      for (final e in _entries)
        if (e.source.id == id)
          InstalledSource(e.source, e.repository, enabled)
        else
          e,
    ];
  }

  @override
  Future<void> uninstall(String id) async {
    _entries = _entries.where((e) => e.source.id != id).toList();
  }

  Never _unsupported() => throw const SourceFailure(
    'External Rust WASM sources run in the native app (Android, Windows, iOS, macOS, Linux).',
  );

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async => _unsupported();

  @override
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes) async =>
      _unsupported();

  @override
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  }) async => _unsupported();

  @override
  Future<Source> installLocalWasm(
    Uint8List bytes, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  }) async => _unsupported();

  @override
  Future<List<RemoteBook>> browse(
    Source source,
    String query,
    int page,
  ) async => _unsupported();

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async => _unsupported();

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async =>
      _unsupported();

  @override
  Future<String> read(Source source, RemoteChapter chapter) async =>
      _unsupported();

  @override
  Future<Uint8List> fetchCover(Source source, Uri image) async =>
      _unsupported();

  @override
  Future<List<SourceSetting>> getSettings(String sourceId) async =>
      _unsupported();

  @override
  Future<void> setSetting(String sourceId, String key, String value) async =>
      _unsupported();

  @override
  Future<void> mergeCookies(
    String sourceId,
    List<HarvestedCookie> cookies,
  ) async => _unsupported();
}
