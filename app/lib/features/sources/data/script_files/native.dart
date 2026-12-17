import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../../../../shared/data/bounded_bytes.dart';
import '../../domain/source.dart';
import 'download.dart';
import 'script_files.dart' show ScriptFiles;
import 'verification.dart';

export 'download.dart' show ScriptPage;

ScriptFiles createScriptFiles() =>
    NativeScriptFiles(support: getApplicationSupportDirectory);

const _storageFailure = SourceFailure(
  'Cannot access the private extension cache.',
);
final _recordName = RegExp(r'^([a-f0-9]{64})\.nrs$');
final _hash = RegExp(r'^[a-f0-9]{64}$');

/// A single local owner serializes publication, reads and garbage collection.
/// Review-only downloads never look up the application support directory.
final class NativeScriptFiles implements ScriptFiles {
  NativeScriptFiles({required this._support, this._visit = visitScriptPage});

  final Future<Directory> Function() _support;
  final VisitScriptPage _visit;
  static Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() work) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return () async {
      await previous;
      try {
        return await work();
      } on SourceFailure {
        rethrow;
      } on Object {
        throw _storageFailure;
      } finally {
        done.complete();
      }
    }();
  }

  @override
  Future<Uint8List> fetch(Uri url) => downloadScript(url, _visit);

  Future<Directory?> _folder({bool create = false}) async {
    final support = await _support();
    if (await _kind(support) != FileSystemEntityType.directory) {
      throw _storageFailure;
    }
    final cache = Directory(path.join(support.path, 'source-scripts-v1'));
    if (await _kind(cache) == FileSystemEntityType.notFound) {
      if (!create) return null;
      await cache.create();
    }
    if (await _kind(cache) != FileSystemEntityType.directory) {
      throw _storageFailure;
    }
    return cache;
  }

  @override
  Future<void> save(ScriptIdentity identity, Uint8List bytes) {
    if (bytes.length != identity.size) return Future.error(corrupt);
    // Snapshot before the first await to prevent a caller changing reviewed bytes.
    final copy = Uint8List.fromList(bytes);
    return _serial(() async {
      await verifyScript(identity, copy);
      final folder = (await _folder(create: true))!;
      final target = _file(folder, identity.sha256);
      final type = await _kind(target);
      if (type != FileSystemEntityType.notFound) {
        if (type != FileSystemEntityType.file) throw _storageFailure;
        final existing = await _readRecord(target, identity.sha256);
        if (listEquals(existing, copy)) return;
        // A recognized but damaged record can be restored by explicitly
        // approving the original bytes. Unmarked files are never overwritten.
      }
      await _publish(target, identity.sha256, copy);
    });
  }

  @override
  Future<String> readScript(Source source) => _serial(() async {
    final identity = source.script;
    if (identity == null) throw corrupt;
    final folder = await _folder();
    if (folder == null) throw corrupt;
    final bytes = await _readRecord(
      _file(folder, identity.sha256),
      identity.sha256,
    );
    return verifyScript(identity, bytes);
  });

  @override
  Future<void> collect(Set<String> keep) {
    final retained = Set<String>.of(keep);
    return _serial(() async {
      if (!retained.every(_hash.hasMatch)) throw _storageFailure;
      final folder = await _folder();
      if (folder == null) return;
      await for (final entry in folder.list(followLinks: false)) {
        if (entry is! File) continue;
        final digest = _recordName
            .firstMatch(path.basename(entry.path))
            ?.group(1);
        if (digest == null || retained.contains(digest)) continue;
        try {
          final bytes = await _readRecord(entry, digest);
          if (await scriptDigest(bytes) != digest) continue;
        } on SourceFailure {
          // A matching name alone does not prove ownership.
          continue;
        }
        if (await _kind(entry) == FileSystemEntityType.file) {
          await entry.delete();
        }
      }
    });
  }
}

Future<FileSystemEntityType> _kind(FileSystemEntity entity) =>
    FileSystemEntity.type(entity.path, followLinks: false);

File _file(Directory folder, String digest) {
  if (!_hash.hasMatch(digest)) throw corrupt;
  return File(path.join(folder.path, '$digest.nrs'));
}

Uint8List _marker(String digest) =>
    utf8.encode('NextReader script v1\n$digest\n');

Future<Uint8List> _readRecord(File file, String digest) async {
  if (await _kind(file) != FileSystemEntityType.file) throw corrupt;
  final marker = _marker(digest);
  final data = await readBoundedBytes(
    file.openRead(),
    maxBytes: ScriptIdentity.maxBytes + marker.length,
    overflow: corrupt,
  );
  if (data.length <= marker.length ||
      !listEquals(Uint8List.sublistView(data, 0, marker.length), marker)) {
    throw corrupt;
  }
  return Uint8List.sublistView(data, marker.length);
}

Future<void> _publish(File target, String digest, Uint8List bytes) async {
  final random = Random.secure();
  final suffix = base64Url.encode(
    List<int>.generate(18, (_) => random.nextInt(256)),
  );
  final pending = File(path.join(target.parent.path, '.pending-$suffix'));
  await pending.create(exclusive: true);
  var published = false;
  try {
    final out = await pending.open(mode: FileMode.writeOnly);
    try {
      await out.writeFrom(_marker(digest));
      await out.writeFrom(bytes);
      await out.flush();
    } finally {
      await out.close();
    }
    // The completed file is published with a single same-directory rename.
    await pending.rename(target.path);
    published = true;
  } finally {
    if (!published && await _kind(pending) == FileSystemEntityType.file) {
      await pending.delete();
    }
  }
}
