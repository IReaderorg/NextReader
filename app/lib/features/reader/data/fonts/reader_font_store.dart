import 'dart:async';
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
    implements
        ReaderFontRepository,
        CancellableFontCatalog,
        CancellableFontPreviews {
  ReaderFontStore({
    String? database,
    this._pick = pickFontStream,
    this._register = _registerSystemFont,
  }) : _database = EngineDatabase(database);

  final EngineDatabase _database;
  final Future<Stream<List<int>>?> Function() _pick;
  final Future<void> Function(ReaderFont, Uint8List) _register;
  final _registrations = <String, Future<void>>{};
  final _reading = <(String, String, int), Future<Uint8List?>>{};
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
  Future<void> _load(ReaderFont font, Uint8List bytes) {
    final active = _registrations[font.digest];
    if (active != null) return active;
    if (_registrations.length >= 32 ||
        _loadedBytes + font.size > 64 * 1024 * 1024) {
      return Future.error(
        const ReaderFontFailure(ReaderFontOperation.register),
      );
    }
    // A specimen and the reader may activate the same face concurrently.
    // Reserve its slot before yielding and release it if the renderer fails.
    _loadedBytes += font.size;
    return _registrations[font.digest] =
        _run(
          ReaderFontOperation.register,
          () => _register(font, bytes),
        ).onError<Object>((error, stack) {
          _registrations.remove(font.digest);
          _loadedBytes -= font.size;
          Error.throwWithStackTrace(error, stack);
        });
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
      // Only overlap shares a read. Later activations must still consult
      // storage, even if Flutter already knows the font.
      final key = (font.digest, font.name, font.size);
      final pending = _reading[key];
      if (pending != null) return pending;
      final request = api.readerFontRead(
        db: db,
        digest: font.digest,
        name: font.name,
        size: font.size,
      );
      _reading[key] = request;
      try {
        return await request;
      } finally {
        unawaited(_reading.remove(key));
      }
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

  // Keep the next style behind the previous transfer even when stopping
  // it races completion. Explicit font downloads use a separate operation.
  Future<void> _previewTail = Future.value();
  Future<void> Function()? _stopPreview;

  @override
  Future<Uint8List> preview(
    String family,
    String variant,
    String script,
  ) async =>
      await previewRequest(family, variant, script).result ??
      (throw const ReaderFontFailure(ReaderFontOperation.read));

  @override
  FontPreviewRequest previewRequest(
    String family,
    String variant,
    String script,
  ) {
    final previous = _stopPreview;
    if (previous != null) {
      unawaited(previous().onError<ReaderFontFailure>((_, _) {}));
    }
    final request = _request<Uint8List>(
      ReaderFontOperation.read,
      (db, id) => api.readerFontPreviewRequest(
        db: db,
        family: family,
        variant: variant,
        script: script,
        operationId: id,
      ),
      (db, id) => api.readerFontPreviewCancel(db: db, operationId: id),
      after: _previewTail,
    );
    _stopPreview = request.cancel;
    _previewTail = request.result
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() {
          if (identical(_stopPreview, request.cancel)) _stopPreview = null;
        });
    return request;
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
  FontDownloadRequest downloadRequest(String family, String variant) =>
      _request<ReaderFont>(ReaderFontOperation.save, (db, id) async {
        final info = await api.readerFontDownloadRequest(
          db: db,
          family: family,
          variant: variant,
          operationId: id,
        );
        return info == null ? null : _saved(info);
      }, (db, id) => api.readerFontDownloadCancel(db: db, operationId: id));

  ({Future<T?> result, Future<void> Function() cancel}) _request<T>(
    ReaderFontOperation operation,
    Future<T?> Function(String db, String id) start,
    Future<void> Function(String db, String id) stop, {
    Future<void>? after,
  }) {
    String? database;
    late final String id;
    var requested = false;
    var settled = false;
    final result = _run<T?>(operation, () async {
      try {
        if (after != null) await after;
        if (requested) return null;
        final db = await _database.path;
        if (requested) return null;
        id = List.generate(
          4,
          (_) => _random.nextInt(0x7fffffff).toRadixString(16).padLeft(8, '0'),
        ).join();
        database = db;
        final value = await start(db, id);
        // A saved face remains authoritative even if cancellation was late.
        if (requested && operation == ReaderFontOperation.read) return null;
        return value;
      } finally {
        settled = true;
      }
    });

    Future<void> cancel() async {
      if (requested || settled) return;
      requested = true;
      final db = database;
      if (db == null) return;
      await _run(ReaderFontOperation.cancel, () => stop(db, id));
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
  Future<void> deselect(ReaderFont font) => _run(
    ReaderFontOperation.selection,
    () async =>
        api.readerFontDeselect(db: await _database.path, digest: font.digest),
  );

  @override
  Future<void> forget(ReaderFont font) => _run(
    ReaderFontOperation.collect,
    () async =>
        api.readerFontForget(db: await _database.path, digest: font.digest),
  );
}
