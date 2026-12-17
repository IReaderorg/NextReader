import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:nextreader/shared/data/managed_blobs.dart';

class _Invalid implements Exception {
  const _Invalid();
}

Future<void> _denied(Future<Object?> Function() operation) async {
  try {
    await operation();
  } on _Invalid {
    return;
  }
  throw StateError('Unsafe record operation succeeded.');
}

Future<void> verifyManagedFiles() async {
  final root = await Directory.systemTemp.createTemp('nextreader-font-test-');
  final folder = Directory('${root.path}/fonts-v1');
  try {
    final files = ManagedBlobs<_Invalid>(
      support: () async => root,
      directory: 'fonts-v1',
      suffix: 'nrf',
      label: 'font',
      maxBytes: 128,
      corrupt: const _Invalid(),
      unavailable: const _Invalid(),
    );
    final data = utf8.encode('bounded local fixture');
    final digest = sha256.convert(data).toString();
    Future<bool> matches(String id, Uint8List bytes) async =>
        sha256.convert(bytes).toString() == id;
    Future<String> inspect(Uint8List bytes) async {
      if (!await matches(digest, bytes)) throw const _Invalid();
      return utf8.decode(bytes);
    }

    await _denied(() => files.read('../bad', inspect));
    await _denied(() => files.save(digest, Uint8List(129), inspect));
    final pending = files.save(digest, data, inspect);
    data[0] = 0;
    await pending;
    if (await files.read(digest, inspect) != 'bounded local fixture') {
      throw StateError('Approval bytes changed.');
    }
    final unmanaged = File('${folder.path}/${'0' * 64}.nrf');
    await unmanaged.writeAsString('keep');
    final record = File('${folder.path}/$digest.nrf');
    final expected = 'NextReader font v1\n$digest\nbounded local fixture';
    if (await record.readAsString() != expected) {
      throw StateError('Unexpected marker.');
    }
    await files.collect({digest}, matches);
    if (!await record.exists()) throw StateError('Live record was removed.');
    await files.collect({}, matches);
    if (await record.exists() || await unmanaged.readAsString() != 'keep') {
      throw StateError('Unexpected collection scope.');
    }
    await unmanaged.delete();
    await folder.delete();
  } finally {
    // Only our random private fixture directory ever participates in cleanup.
    final parent = await root.parent.resolveSymbolicLinks();
    final temp = await Directory.systemTemp.resolveSymbolicLinks();
    if (parent == temp &&
        root.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('nextreader-font-test-')) {
      await root.delete(recursive: true);
    }
  }
}

Future<void> main() => verifyManagedFiles();
