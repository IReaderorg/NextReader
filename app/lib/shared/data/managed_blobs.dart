import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as path;

import 'bounded_bytes.dart';

final _hash = RegExp(r'^[a-f0-9]{64}$');
final _component = RegExp(r'^[a-z][a-z0-9-]{0,63}$');

/// Program-owned, content-addressed files. Each client supplies its own marker,
/// size limit, errors and content validator. Never derives paths from filenames
/// or unverified metadata, never overwrites unmarked files or follows links.
final class ManagedBlobs<E extends Exception> {
  ManagedBlobs({
    required this._support,
    required this.directory,
    required this.suffix,
    required this.label,
    required this.maxBytes,
    required this.corrupt,
    required this.unavailable,
  }) {
    if (![directory, suffix, label].every(_component.hasMatch) ||
        maxBytes <= 0) {
      throw ArgumentError('Invalid cache namespace or size limit.');
    }
  }
  final Future<Directory> Function() _support;
  final String directory, suffix, label;
  final int maxBytes;
  final E corrupt, unavailable;
  late final _recordName = RegExp(r'^([a-f0-9]{64})\.' + suffix + r'$');

  // Serialize repair, reads and collection across instances in this isolate.
  static Future<void> _tail = Future.value();

  Future<T> _serial<T>(Future<T> Function() work) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return () async {
      await previous;
      try {
        return await work();
      } on E {
        rethrow;
      } on Object {
        throw unavailable;
      } finally {
        done.complete();
      }
    }();
  }

  Future<Directory?> _folder({bool create = false}) async {
    final support = await _support();
    if (await _kind(support) != FileSystemEntityType.directory) {
      throw unavailable;
    }
    final cache = Directory(path.join(support.path, directory));
    if (await _kind(cache) == FileSystemEntityType.notFound) {
      if (!create) return null;
      await cache.create();
    }
    if (await _kind(cache) != FileSystemEntityType.directory) {
      throw unavailable;
    }
    return cache;
  }

  Future<void> save<T>(
    String digest,
    Uint8List bytes,
    Future<T> Function(Uint8List) inspect,
  ) {
    if (!_hash.hasMatch(digest) || bytes.isEmpty || bytes.length > maxBytes) {
      return Future.error(corrupt);
    }
    final copy = Uint8List.fromList(bytes);
    return _serial(() async {
      await inspect(copy.asUnmodifiableView());
      final folder = (await _folder(create: true))!;
      final target = _file(folder, digest);
      final type = await _kind(target);
      if (type != FileSystemEntityType.notFound) {
        if (type != FileSystemEntityType.file) throw unavailable;
        final existing = await _readRecord(target, digest);
        if (_same(existing, copy)) return;
        // A recognized but damaged record can be restored by explicitly
        // approving the original bytes. Unmarked files are never overwritten.
      }
      await _publish(target, digest, copy);
    });
  }

  Future<T> read<T>(String digest, Future<T> Function(Uint8List) inspect) =>
      _serial(() async {
        if (!_hash.hasMatch(digest)) throw corrupt;
        final folder = await _folder();
        if (folder == null) throw corrupt;
        return inspect(await _readRecord(_file(folder, digest), digest));
      });
  Future<void> collect(
    Set<String> keep,
    Future<bool> Function(String digest, Uint8List bytes) matches,
  ) {
    final retained = Set<String>.of(keep);
    return _serial(() async {
      if (!retained.every(_hash.hasMatch)) throw unavailable;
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
          if (!await matches(digest, bytes)) continue;
        } on E {
          // A matching name alone does not prove ownership.
          continue;
        }
        if (await _kind(entry) == FileSystemEntityType.file) {
          await entry.delete();
        }
      }
    });
  }

  File _file(Directory folder, String digest) {
    if (!_hash.hasMatch(digest)) throw corrupt;
    return File(path.join(folder.path, '$digest.$suffix'));
  }

  Uint8List _marker(String digest) =>
      utf8.encode('NextReader $label v1\n$digest\n');

  Future<Uint8List> _readRecord(File file, String digest) async {
    if (await _kind(file) != FileSystemEntityType.file) throw corrupt;
    final marker = _marker(digest);
    final data = await readBoundedBytes(
      file.openRead(),
      maxBytes: maxBytes + marker.length,
      overflow: corrupt,
    );
    if (data.length <= marker.length ||
        !_same(Uint8List.sublistView(data, 0, marker.length), marker)) {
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
}

Future<FileSystemEntityType> _kind(FileSystemEntity entity) =>
    FileSystemEntity.type(entity.path, followLinks: false);

bool _same(Uint8List left, Uint8List right) {
  if (left.length != right.length) return false;
  for (int index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}
