import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;

import '../../../../bridge/api_client.dart' as api;
import '../../../../bridge/engine.dart' show EngineDatabase;
import '../../../../bridge/wire.dart' as wire;
import '../../../../bridge/picked_file.dart' show pickFontStream;
import '../../../../shared/data/bounded_bytes.dart';
import '../../domain/reader_font.dart';

Future<void> _registerSystemFont(ReaderFont font, Uint8List bytes) async {
  final file =
      bytes.offsetInBytes == 0 && bytes.length == bytes.buffer.lengthInBytes
      ? bytes
      : Uint8List.fromList(bytes);
  final loader = FontLoader(font.family)
    ..addFont(Future.value(ByteData.sublistView(file)));
  await loader.load();
}

/// Native and web use the same Rust library. Only picking a source and
/// registering the verified face with the renderer depend on Flutter.
final class ReaderFontStore
    implements ReaderFontRepository, CancellableFontCatalog {
  ReaderFontStore({
    String? database,
    this._pick = pickFontStream,
    this._register = _registerSystemFont,
  }) : _database = EngineDatabase(database);

  final EngineDatabase _database;
  final Future<Stream<List<int>>?> Function() _pick;
  final Future<void> Function(ReaderFont, Uint8List) _register;
  final _loaded = <String>{};
  int _loadedBytes = 0;

  Future<T> _run<T>(
    ReaderFontOperation operation,
    Future<T> Function() action,
  ) async {
    try {
      return await action();
    } on ReaderFontFailure {
      rethrow;
    } on Object catch (error) {
      throw ReaderFontFailure(operation, error);
    }
  }

  // Flutter keeps registrations until process exit, even when the user
  // deletes the saved copy. Bound this separate renderer resource.
  Future<void> _load(ReaderFont font, Uint8List bytes) async {
    if (_loaded.contains(font.digest)) return;
    if (_loaded.length >= 32 || _loadedBytes + font.size > 64 * 1024 * 1024) {
      throw const ReaderFontFailure(ReaderFontOperation.register);
    }
    await _run(ReaderFontOperation.register, () => _register(font, bytes));
    _loaded.add(font.digest);
    _loadedBytes += font.size;
  }

  @override
  Future<ReaderFont?> importFont() async {
    final stream = await _run(ReaderFontOperation.pick, _pick);
    if (stream == null) return null;
    final data = await _run(
      ReaderFontOperation.pick,
      () => readBoundedBytes(
        stream,
        maxBytes: ReaderFont.maxBytes,
        overflow: const ReaderFontFailure(ReaderFontOperation.pick),
      ),
    );
    final result = await _run(
      ReaderFontOperation.save,
      () async => api.readerFontSave(db: await _database.path, data: data),
    );
    final font = ReaderFont.restore({
      'digest': result.digest,
      'name': result.name,
      'size': result.size,
    });
    if (font == null || font.size != data.length) {
      throw const ReaderFontFailure(ReaderFontOperation.register);
    }
    await _load(font, data);
    return font;
  }

  @override
  Future<void> activate(ReaderFont font, {bool Function()? current}) async {
    if (current?.call() == false) return;
    final bytes = await _run(ReaderFontOperation.read, () async {
      final db = await _database.path;
      if (current?.call() == false) return null;
      return api.readerFontRead(
        db: db,
        digest: font.digest,
        name: font.name,
        size: font.size,
      );
    });
    if (current?.call() == false) return;
    if (bytes == null) throw const ReaderFontFailure(ReaderFontOperation.read);
    await _load(font, bytes);
  }

  @override
  Future<void> collect(ReaderFont? selected) => _run(
    ReaderFontOperation.collect,
    () async => api.readerFontCollect(
      db: await _database.path,
      keep: [if (selected != null) selected.digest],
    ),
  );

  ReaderFont _saved(wire.ReaderFontInfo info) =>
      ReaderFont.restore({
        'digest': info.digest,
        'name': info.name,
        'size': info.size,
        'saved': true,
      }) ??
      (throw const ReaderFontFailure(ReaderFontOperation.read));

  @override
  Future<FontCatalogPage> browse({
    required String search,
    required String category,
    required String script,
    required String order,
    required bool favoritesOnly,
    required int offset,
  }) => _run(ReaderFontOperation.read, () async {
    final page = await api.readerFontCatalog(
      db: await _database.path,
      query: wire.ReaderFontQuery(
        search: search,
        category: category,
        script: script,
        order: order,
        favoritesOnly: favoritesOnly,
        offset: offset,
      ),
    );
    return (
      total: page.total,
      scripts: page.scripts,
      families: [
        for (final family in page.families)
          (
            name: family.name,
            category: family.category,
            variants: family.variants,
            favorite: family.favorite,
          ),
      ],
      downloads: [
        for (final row in page.downloads)
          (family: row.family, variant: row.variant, font: _saved(row.info)),
      ],
    );
  });

  // At most one preview in flight. Drop intervening style choices before
  // they can start a request, without delaying explicit downloads.
  Future<void> _previewTail = Future.value();
  int _previewTicket = 0;

  @override
  Future<Uint8List> preview(String family, String variant, String script) {
    final ticket = ++_previewTicket;
    final result = _previewTail.then(
      (_) => _run(ReaderFontOperation.read, () async {
        if (ticket != _previewTicket) {
          throw const ReaderFontFailure(ReaderFontOperation.read);
        }
        return api.readerFontPreview(
          db: await _database.path,
          family: family,
          variant: variant,
          script: script,
        );
      }),
    );
    _previewTail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  @override
  Future<ReaderFont> download(String family, String variant) => _run(
    ReaderFontOperation.save,
    () async => _saved(
      await api.readerFontDownload(
        db: await _database.path,
        family: family,
        variant: variant,
      ),
    ),
  );

  static final _random = Random.secure();

  @override
  FontDownloadRequest downloadRequest(String family, String variant) {
    String? database;
    late final String id;
    var requested = false;
    var settled = false;
    final result = _run<ReaderFont?>(ReaderFontOperation.save, () async {
      try {
        final db = await _database.path;
        if (requested) return null;
        id = List.generate(
          4,
          (_) => _random.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0'),
        ).join();
        database = db;
        final info = await api.readerFontDownloadRequest(
          db: db,
          family: family,
          variant: variant,
          operationId: id,
        );
        return info == null ? null : _saved(info);
      } finally {
        settled = true;
      }
    });

    Future<void> cancel() async {
      if (requested || settled) return;
      requested = true;
      final db = database;
      if (db == null) return;
      await _run(
        ReaderFontOperation.cancel,
        () => api.readerFontDownloadCancel(db: db, operationId: id),
      );
    }

    return (result: result, cancel: cancel);
  }

  @override
  Future<void> favorite(String family, bool value) => _run(
    ReaderFontOperation.save,
    () async => api.readerFontFavorite(
      db: await _database.path,
      family: family,
      value: value,
    ),
  );

  @override
  Future<void> keep(ReaderFont font) => _run(
    ReaderFontOperation.save,
    () async =>
        api.readerFontKeep(db: await _database.path, digest: font.digest),
  );

  @override
  Future<void> forget(ReaderFont font) => _run(
    ReaderFontOperation.collect,
    () async =>
        api.readerFontForget(db: await _database.path, digest: font.digest),
  );
}
