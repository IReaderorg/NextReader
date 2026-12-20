import 'dart:io';

import 'package:path/path.dart' as path;

typedef _Stamp = (int, DateTime, DateTime);

Future<_Stamp?> _fileStamp(String name) async {
  final type = await FileSystemEntity.type(name, followLinks: false);
  if (type == FileSystemEntityType.notFound) return null;
  if (type != FileSystemEntityType.file) throw StateError('type');
  final stat = await FileStat.stat(name);
  if (stat.type != type) throw StateError('changed');
  return (stat.size, stat.modified, stat.changed);
}

/// Only used by the single-process, signed startup lab after ProbeScope checks
/// its private database. The regular Rust owner migrates and checks the copy.
/// SQLite reconstructs its shared memory index from the copied WAL.
Future<int> reviewStartupCopy(
  File database,
  Future<int> Function(File copy) review,
) async {
  if (path.basename(database.path) != 'library.sqlite3') {
    throw StateError('scope');
  }
  final wal = File('${database.path}-wal');
  Future<(_Stamp, _Stamp?)> snapshot() async {
    final main = await _fileStamp(database.path);
    final log = await _fileStamp(wal.path);
    if (main == null ||
        main.$1 <= 0 ||
        main.$1 + (log?.$1 ?? 0) > 32 * 1024 * 1024 ||
        await _fileStamp('${database.path}-journal') != null) {
      throw StateError('fixture');
    }
    return (main, log);
  }

  final before = await snapshot();
  final temp = await database.parent.createTemp('.startup-review-');
  try {
    final copy = await database.copy(path.join(temp.path, 'library.sqlite3'));
    if (before.$2 != null) await wal.copy('${copy.path}-wal');
    if (await snapshot() != before) throw StateError('changed');
    final count = await review(copy);
    if (await snapshot() != before) throw StateError('changed');
    return count;
  } finally {
    await temp.delete(recursive: true);
  }
}
