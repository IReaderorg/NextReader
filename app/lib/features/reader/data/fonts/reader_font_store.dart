import 'dart:typed_data';

import 'package:flutter/services.dart' show FontLoader;

import '../../../../bridge/api_client.dart' as api;
import '../../../../bridge/engine.dart' show EngineDatabase;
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
final class ReaderFontStore implements ReaderFontRepository {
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
}
