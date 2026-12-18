import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../bridge/engine.dart';
import '../../../bridge/generated/api.dart' as api;
import '../../../bridge/generated/data/wasm_sources.dart' as wire;
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../domain/webview_handoff.dart';
import 'wasm_backend_web.dart' show createPreviewWasmBackend;

WasmSourceBackend createWasmBackend({
  void Function(Source source, Uri book, Uri image)? onCover,
}) => Platform.environment.containsKey('FLUTTER_TEST')
    ? createPreviewWasmBackend()
    : NativeWasmBackend(onCover: onCover);

final class NativeWasmBackend implements WasmSourceBackend {
  NativeWasmBackend({this.directory, this.onCover});

  final String? directory;
  final void Function(Source source, Uri book, Uri image)? onCover;
  Future<String>? _root;

  Future<String> _dir() async {
    try {
      return await (_root ??= _open());
    } catch (_) {
      _root = null;
      rethrow;
    }
  }

  Future<String> _open() async {
    await ensureEngine();
    return directory ??
        path.join(
          (await getApplicationSupportDirectory()).path,
          'wasm_sources',
        );
  }

  Source _mapSource(wire.WasmInstalledSource row) {
    final origins = List<String>.unmodifiable(row.approvedOrigins);
    final base = Uri.parse(origins.first);
    return Source(
      id: row.id,
      name: row.name,
      base: base,
      language: row.lang,
      version: row.version,
      adult: row.nsfw,
      sha256: row.sha256,
      origins: origins,
      coverOrigins: List<String>.unmodifiable(row.coverOrigins),
      description: row.description,
    );
  }

  InstalledSource _mapInstalled(wire.WasmInstalledSource row) =>
      InstalledSource(
        _mapSource(row),
        row.repositoryUrl == null ? null : Uri.tryParse(row.repositoryUrl!),
        row.enabled,
      );

  Never _fail(Object error) {
    if (error is SourceFailure) throw error;
    throw SourceFailure(error.toString());
  }

  @override
  Future<List<InstalledSource>> load() async {
    try {
      final rows = await api.wasmListSources(dir: await _dir());
      return [for (final row in rows) _mapInstalled(row)];
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<void> save(List<InstalledSource> entries) async {
    // Rust owns persisted source installation state via install/enable/uninstall.
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    try {
      await api.wasmSetSourceEnabled(
        dir: await _dir(),
        sourceId: id,
        enabled: enabled,
      );
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<void> uninstall(String id) async {
    try {
      await api.wasmUninstallSource(dir: await _dir(), sourceId: id);
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<WasmRepoIndex> fetchRepositoryIndex(Uri url) async {
    try {
      await ensureEngine();
      final idx = await api.wasmFetchRepositoryIndex(url: url.toString());
      return WasmRepoIndex(
        repoVersion: idx.repoVersion,
        name: idx.name,
        sources: [
          for (final s in idx.sources)
            WasmRepoEntry(
              id: s.id,
              name: s.name,
              language: s.lang,
              version: s.version,
              abi: s.abi,
              adult: s.nsfw,
              origins: List.unmodifiable(s.origins),
              coverOrigins: List.unmodifiable(s.coverOrigins),
              wasmUrl: s.wasmUrl,
              sha256: s.sha256,
              iconUrl: s.iconUrl,
              description: s.description,
            ),
        ],
      );
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<LocalWasmPreview> inspectLocalWasm(Uint8List bytes) async {
    try {
      await ensureEngine();
      final info = await api.wasmInspectBytes(wasmBytes: bytes);
      return LocalWasmPreview(
        id: info.id,
        name: info.name,
        language: info.lang,
        version: info.version,
        adult: info.nsfw,
        baseUrls: List.unmodifiable(info.baseUrls),
        description: info.description,
        sha256: info.sha256,
        bytes: bytes,
      );
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<Source> installFromRepo(
    WasmRepoEntry entry, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
    Uri? repository,
  }) async {
    try {
      final installed = await api.wasmInstallFromUrl(
        dir: await _dir(),
        wasmUrl: entry.wasmUrl,
        expectedSha256: entry.sha256,
        approvedOrigins: approvedOrigins,
        coverOrigins: coverOrigins,
        repositoryUrl: repository?.toString(),
      );
      return _mapSource(installed);
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<Source> installLocalWasm(
    Uint8List bytes, {
    required List<String> approvedOrigins,
    required List<String> coverOrigins,
  }) async {
    try {
      final installed = await api.wasmInstallFromBytes(
        dir: await _dir(),
        wasmBytes: bytes,
        approvedOrigins: approvedOrigins,
        coverOrigins: coverOrigins,
      );
      return _mapSource(installed);
    } catch (error) {
      _fail(error);
    }
  }

  List<RemoteBook> _mapBooks(Source source, wire.WasmBookPage page) {
    final out = <RemoteBook>[];
    for (final b in page.books) {
      final bookUri = Uri.tryParse(b.key) ?? source.base.resolve(b.key);
      if (b.coverUrl case final cover?) {
        final coverUri = Uri.tryParse(cover);
        if (coverUri != null) onCover?.call(source, bookUri, coverUri);
      }
      out.add((title: b.title, author: b.author ?? '', url: bookUri));
    }
    return out;
  }

  @override
  Future<List<RemoteBook>> browse(Source source, String query, int page) async {
    try {
      final result = query.trim().isEmpty
          ? await api.wasmSourceBookList(
              dir: await _dir(),
              sourceId: source.id,
              listingId: 'popular',
              page: page,
            )
          : await api.wasmSourceSearch(
              dir: await _dir(),
              sourceId: source.id,
              query: query.trim(),
              page: page,
            );
      return _mapBooks(source, result);
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<List<RemoteBook>> browseOrdered(
    Source source,
    SourceOrder order,
    int page,
  ) async {
    try {
      final listingId = switch (order) {
        SourceOrder.popular => 'popular',
        SourceOrder.latest => 'latest',
      };
      final result = await api.wasmSourceBookList(
        dir: await _dir(),
        sourceId: source.id,
        listingId: listingId,
        page: page,
      );
      return _mapBooks(source, result);
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<BookDetails> details(Source source, RemoteBook book) async {
    try {
      final dir = await _dir();
      final info = await api.wasmSourceBookDetails(
        dir: dir,
        sourceId: source.id,
        bookKey: book.url.toString(),
      );
      if (info.coverUrl case final cover?) {
        final coverUri = Uri.tryParse(cover);
        if (coverUri != null) onCover?.call(source, book.url, coverUri);
      }

      final chapters = <RemoteChapter>[];
      final seen = <String>{};
      for (var page = 1; page <= 100; page++) {
        final batch = await api.wasmSourceChapters(
          dir: dir,
          sourceId: source.id,
          bookKey: info.key,
          page: page,
        );
        for (final ch in batch.chapters) {
          if (!seen.add(ch.key)) continue;
          final uri = Uri.tryParse(ch.key) ?? source.base.resolve(ch.key);
          chapters.add((title: ch.title, url: uri));
        }
        if (!batch.hasNextPage || batch.chapters.isEmpty) break;
      }

      return (
        book: (
          title: info.title.isEmpty ? book.title : info.title,
          author: info.author ?? book.author,
          url: book.url,
        ),
        summary: info.description ?? '',
        chapters: chapters,
      );
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<String> read(Source source, RemoteChapter chapter) async {
    try {
      final pages = await api.wasmSourceChapterContent(
        dir: await _dir(),
        sourceId: source.id,
        chapterKey: chapter.url.toString(),
      );
      final buffer = StringBuffer();
      for (final page in pages) {
        if (page.text case final text? when text.trim().isNotEmpty) {
          if (buffer.isNotEmpty) buffer.write('\n\n');
          buffer.write(text.trim());
        } else if (page.html case final html? when html.trim().isNotEmpty) {
          if (buffer.isNotEmpty) buffer.write('\n\n');
          buffer.write(html.trim());
        }
      }
      final text = buffer.toString();
      if (text.isEmpty) {
        throw const SourceFailure('Chapter contained no readable text.');
      }
      return text;
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<Uint8List> fetchCover(Source source, Uri image) async {
    try {
      return await api.wasmSourceFetchCover(
        dir: await _dir(),
        sourceId: source.id,
        url: image.toString(),
      );
    } catch (error) {
      _fail(error);
    }
  }

  @override
  Future<void> mergeCookies(
    String sourceId,
    List<HarvestedCookie> cookies,
  ) async {
    try {
      await api.wasmSourceMergeCookies(
        dir: await _dir(),
        sourceId: sourceId,
        cookies: [
          for (final c in cookies)
            wire.WasmCookie(
              name: c.name,
              value: c.value,
              domain: c.domain,
              path: c.path,
              secure: c.secure,
            ),
        ],
      );
    } catch (error) {
      _fail(error);
    }
  }
}
