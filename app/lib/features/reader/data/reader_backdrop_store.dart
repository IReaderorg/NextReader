import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart' show EngineDatabase;
import '../../../bridge/picked_file.dart' show pickReaderBackdropStream;
import '../../../shared/data/bounded_bytes.dart';
import '../domain/reader_backdrop.dart';

String? _currentOrigin() => api.readerPaperOrigin;

/// The renderer owns the preview. Only Rust validates, normalizes and stores it.
final class EngineReaderBackdropStore implements ReaderBackdropStore {
  EngineReaderBackdropStore({
    EngineDatabase? database,
    String? Function() origin = _currentOrigin,
    this._pick = pickReaderBackdropStream,
    this._prepare = api.readerPaperPrepare,
    this._selection = api.readerPaperSelection,
    this._read = api.readerPaperRead,
    this._replace = api.readerPaperReplace,
    this._remove = api.readerPaperRemove,
  }) : _database = database ?? EngineDatabase(),
       _origin = origin,
       _destination = origin();

  final EngineDatabase _database;
  final String? Function() _origin;
  final String? _destination;
  final Future<Stream<List<int>>?> Function() _pick;
  final Future<Uint8List> Function({required Uint8List bytes}) _prepare;
  final Future<String?> Function({required String db}) _selection;
  final Future<Uint8List> Function({
    required String db,
    required String expected,
  })
  _read;
  final Future<String> Function({
    required String db,
    String? expected,
    required Uint8List bytes,
  })
  _replace;
  final Future<void> Function({required String db, required String expected})
  _remove;
  Future<void> _writes = Future.value();

  @override
  BackdropAccess get access {
    // A disclosure for one local library never authorizes another server.
    final current = _origin();
    if (current == null || current != _destination) {
      return BackdropAccess.unavailable;
    }
    return current == 'native'
        ? BackdropAccess.native
        : BackdropAccess.localServer;
  }

  void _requireAccess(BackdropOperation operation) {
    if (access == BackdropAccess.unavailable) {
      throw BackdropFailure(BackdropIssue.unavailable, operation);
    }
  }

  Uint8List _bounded(Uint8List bytes, BackdropOperation operation) {
    if (bytes.isEmpty) {
      throw BackdropFailure(BackdropIssue.invalidImage, operation);
    }
    if (bytes.length > ReaderBackdropStore.maxBytes) {
      throw BackdropFailure(BackdropIssue.tooLarge, operation);
    }
    return bytes;
  }

  Future<T> _run<T>(
    BackdropOperation operation,
    Future<T> Function() action,
  ) async {
    try {
      _requireAccess(operation);
      final result = await action();
      _requireAccess(operation);
      return result;
    } on BackdropFailure {
      rethrow;
    } catch (error, stack) {
      final code = error is PlatformException ? error.code : error.toString();
      final issue = switch (code) {
        'paper.limit' => BackdropIssue.tooLarge,
        'paper.invalid' || 'paper.damaged' => BackdropIssue.invalidImage,
        'paper.stale' => BackdropIssue.conflict,
        'paper.unavailable' => BackdropIssue.unavailable,
        _ => BackdropIssue.failed,
      };
      Error.throwWithStackTrace(
        BackdropFailure(issue, operation, error),
        stack,
      );
    }
  }

  @override
  Future<Uint8List?> pickAndPrepare({
    required Future<bool> Function() canPrepare,
  }) async {
    final original = await _run(BackdropOperation.pick, () async {
      final stream = await _pick();
      if (stream == null || !await canPrepare()) return null;
      _requireAccess(BackdropOperation.pick);
      final bytes = await readBoundedBytes(
        stream,
        maxBytes: ReaderBackdropStore.maxBytes,
        overflow: const BackdropFailure(
          BackdropIssue.tooLarge,
          BackdropOperation.pick,
        ),
      );
      return _bounded(bytes, BackdropOperation.pick);
    });
    if (original == null) return null;
    return _run(BackdropOperation.prepare, () async {
      // The library resolver initializes native FFI. A lock or navigation
      // while streaming the selection must prevent any transfer.
      await _database.path;
      if (!await canPrepare()) return null;
      _requireAccess(BackdropOperation.prepare);
      return _bounded(
        await _prepare(bytes: original),
        BackdropOperation.prepare,
      );
    });
  }

  // Reads on returning to the reader wait for approved changes. A failed
  // write reports to its caller without blocking a fresh revision check.
  Future<T> _storage<T>(
    BackdropOperation operation,
    Future<T> Function(String db) call,
  ) {
    final pending = _writes;
    final result = _run(operation, () async {
      await pending;
      final db = await _database.path;
      _requireAccess(operation);
      return call(db);
    });
    if (operation == BackdropOperation.replace ||
        operation == BackdropOperation.remove) {
      _writes = result.then<void>((_) {}, onError: (Object _) {});
    }
    return result;
  }

  @override
  Future<String?> revision() =>
      _storage(BackdropOperation.selection, (db) => _selection(db: db));

  @override
  Future<Uint8List> read(String revision) => _storage(
    BackdropOperation.read,
    (db) async => _bounded(
      await _read(db: db, expected: revision),
      BackdropOperation.read,
    ),
  );

  @override
  Future<String> replace(
    String? expectedRevision,
    Uint8List canonicalPng,
  ) async {
    final approved = _bounded(canonicalPng, BackdropOperation.replace);
    return _storage(
      BackdropOperation.replace,
      (db) => _replace(db: db, expected: expectedRevision, bytes: approved),
    );
  }

  @override
  Future<void> remove(String expectedRevision) => _storage(
    BackdropOperation.remove,
    (db) => _remove(db: db, expected: expectedRevision),
  );
}
