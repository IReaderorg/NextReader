import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'codec.dart';
import 'contract.dart';

/// Handles short reads and multiple frames coalesced in a single pipe read.
final class WorkerFrames {
  WorkerFrames(Stream<List<int>> bytes) : _bytes = StreamIterator(bytes);
  final StreamIterator<List<int>> _bytes;
  List<int> _chunk = const [];
  int _offset = 0;
  int _remaining = 8 << 20;

  Future<Uint8List> read() async {
    final header = await _take(4);
    final size = ByteData.sublistView(header).getUint32(0);
    if (size == 0 || size > maxFrameBytes || size + 4 > _remaining) invalid();
    _remaining -= size + 4;
    return _take(size);
  }

  Future<Uint8List> _take(int size) async {
    final result = Uint8List(size);
    var used = 0;
    while (used < size) {
      if (_offset == _chunk.length) {
        if (!await _bytes.moveNext()) throw const JsWorkerException('worker');
        _chunk = _bytes.current;
        _offset = 0;
      }
      final count = (_chunk.length - _offset).clamp(0, size - used);
      result.setRange(used, used + count, _chunk, _offset);
      used += count;
      _offset += count;
    }
    return result;
  }

  Future<void> close() => _bytes.cancel();
}

final class WindowsTransport implements JsTransport {
  WindowsTransport() : _directory = path.dirname(Platform.resolvedExecutable);

  @visibleForTesting
  WindowsTransport.testHarness(String directory)
    : _directory = const bool.fromEnvironment('NEXTREADER_TEST_WINDOWS_HOST')
          ? directory
          : throw UnsupportedError('Test supervisor is disabled');
  final String _directory;

  String get _exe => path.join(_directory, 'nextreader-js-supervisor.exe');

  @override
  Future<bool> available() async {
    return Platform.isWindows &&
        path.isAbsolute(_exe) &&
        await FileSystemEntity.type(_exe, followLinks: false) ==
            FileSystemEntityType.file;
  }

  @override
  Future<Uint8List> execute(JsExchange exchange) async {
    exchange.cancel.check();
    final process = await Process.start(
      _exe,
      const [],
      workingDirectory: path.dirname(_exe),
      includeParentEnvironment: false,
      // Dart on Windows rejects a completely empty environment block.
      environment: const {'NEXTREADER_SOURCE_IPC': '1'},
    );
    var finished = false;
    final exit = process.exitCode.then((code) {
      finished = true;
      return code;
    });
    void stop() {
      if (!finished) process.kill();
    }

    final frames = WorkerFrames(process.stdout);
    final diagnostics = process.stderr.drain<void>();
    void Function()? unsubscribe;
    var remaining = 20 << 20;

    Future<void> write(Uint8List data) async {
      exchange.cancel.check();
      if (data.isEmpty ||
          data.length > maxFrameBytes ||
          data.length + 4 > remaining) {
        invalid();
      }
      remaining -= data.length + 4;
      final header = ByteData(4)..setUint32(0, data.length);
      process.stdin.add(header.buffer.asUint8List());
      process.stdin.add(data);
      await process.stdin.flush();
    }

    try {
      unsubscribe = exchange.cancel.onCancel(stop);
      await write(exchange.request);
      while (true) {
        final bytes = await frames.read();
        exchange.cancel.check();
        final event = bytes.length > 64 << 10
            ? await compute(decodeFrame, bytes, debugLabel: 'Read source event')
            : decodeFrame(bytes);
        if (event['type'] != 'fetch') {
          await process.stdin.close();
          if (await exit.timeout(const Duration(seconds: 3)) != 0) {
            throw const JsWorkerException('worker');
          }
          return bytes;
        }
        final request = event['request'];
        if (request is! Map<String, Object?> || bytes.length > 128 << 10) {
          invalid();
        }
        final reply = await exchange.fetch({
          ...request,
          'serial': event['serial'],
          'maxBytes': event['maxBytes'],
          'remainingMs': event['remainingMs'],
        });
        await write(
          utf8.encode(
            jsonEncode({
              'v': 1,
              'type': reply == null ? 'denied' : 'response',
              'serial': event['serial'],
              ...?reply,
            }),
          ),
        );
      }
    } finally {
      unsubscribe?.call();
      if (!finished) stop();
      await frames.close();
      try {
        await process.stdin.close();
      } on IOException {
        // The private supervisor may already have exited.
      }
      await diagnostics;
    }
  }
}
