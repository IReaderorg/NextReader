import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../../shared/data/bounded_bytes.dart';
import '../domain/speech_server.dart';

/// One in-flight utterance. Pausing or seeking closes the request and prevents
/// any follow-up poll or download from a stale Gradio job.
final class ServerSynthesis implements SpeechSynthesis {
  ServerSynthesis({
    required this._validate,
    this.createClient = http.Client.new,
    this.timeout = const Duration(seconds: 45),
  });
  final Future<void> Function(Uint8List bytes) _validate;
  final http.Client Function() createClient;
  final Duration timeout;
  _Request? _active;
  static const _failure = SynthesisFailure();

  @override
  void cancel() => _active?.cancel();

  @override
  Future<Uint8List> render(SpeechServer server, String passage) async {
    if (passage.length > 320 || passage.trim().isEmpty) throw _failure;
    cancel();
    final task = _Request(createClient());
    _active = task;
    try {
      final response = await Future.any([
        task.render(server, passage).then((bytes) async {
          if (task.cancelled.isCompleted) throw _failure;
          await _validate(bytes);
          return bytes;
        }),
        task.cancelled.future.then<Uint8List>((_) => throw _failure),
      ]).timeout(timeout);
      if (task.cancelled.isCompleted) throw _failure;
      return response;
    } on SynthesisFailure {
      rethrow;
    } on Exception {
      // Never surface HTTP errors, response bodies or request parameters.
      throw _failure;
    } finally {
      task.cancel();
      if (identical(task, _active)) _active = null;
    }
  }
}

final class _Request {
  _Request(this.client);
  final http.Client client;
  final cancelled = Completer<void>();
  static const _failure = SynthesisFailure();
  static const _audio = 6 * 1024 * 1024;

  void cancel() {
    if (cancelled.isCompleted) return;
    cancelled.complete();
    client.close();
  }

  Future<Uint8List> _read(
    Uri target, {
    Map<String, String>? form,
    Object? jsonBody,
    int limit = 128 * 1024,
  }) async {
    if (cancelled.isCompleted) throw _failure;
    final request = http.AbortableRequest(
      form == null && jsonBody == null ? 'GET' : 'POST',
      target,
      abortTrigger: cancelled.future,
    )..followRedirects = false;
    if (form != null) request.bodyFields = form;
    if (jsonBody != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = utf8.encode(jsonEncode(jsonBody));
    }
    final response = await client.send(request);
    if (response.statusCode != 200 ||
        (response.contentLength ?? 0) > limit ||
        cancelled.isCompleted) {
      await response.stream.listen(null).cancel();
      throw _failure;
    }
    return readBoundedBytes(
      response.stream,
      maxBytes: limit,
      overflow: _failure,
    );
  }

  Future<Uint8List> render(SpeechServer server, String passage) async {
    final endpoint = server.service;
    switch (server.kind) {
      case ServerKind.coqui:
        return _read(
          endpoint,
          form: {
            'text': passage,
            if (server.speaker.isNotEmpty) 'speaker_id': server.speaker,
            if (server.language.isNotEmpty) 'language_id': server.language,
          },
          limit: _audio,
        );
      case ServerKind.piper:
        return _read(
          endpoint,
          jsonBody: {
            'text': passage,
            if (server.speaker.isNotEmpty) 'voice': server.speaker,
          },
          limit: _audio,
        );
      case ServerKind.openai:
        return _read(
          endpoint,
          jsonBody: {
            'model': server.model,
            'input': passage,
            'voice': server.speaker,
            'response_format': 'wav',
            'speed': server.speed,
          },
          limit: _audio,
        );
      case ServerKind.gradio:
        final bytes = await _read(
          endpoint,
          jsonBody: {
            'data': [
              for (final item in server.parameters)
                item == '{text}' ? passage : item,
            ],
          },
        );
        final job = jsonDecode(utf8.decode(bytes));
        final id = job is Map ? job['event_id'] : null;
        if (id is! String || !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id)) {
          throw _failure;
        }
        final event = await _read(
          endpoint.replace(path: '${endpoint.path}/$id'),
        );
        final file = _result(utf8.decode(event), server.output);
        return _read(_fileUri(server, file), limit: _audio);
    }
  }

  Map<Object?, Object?> _result(String events, int index) {
    var complete = false;
    for (final line in const LineSplitter().convert(events)) {
      if (line.isEmpty) complete = false;
      if (line.startsWith('event:')) {
        final type = line.substring(6).trim();
        if (type == 'error') throw _failure;
        complete = type == 'complete';
      } else if (complete && line.startsWith('data:')) {
        final result = jsonDecode(line.substring(5));
        if (result is List && index < result.length && result[index] is Map) {
          return result[index] as Map<Object?, Object?>;
        }
        throw _failure;
      }
    }
    throw _failure;
  }

  Uri _fileUri(SpeechServer server, Map<Object?, Object?> file) {
    final prefix = server.legacy ? '/file=' : '/gradio_api/file=';
    final path = file['path'];
    final raw =
        file['url'] ??
        (path is String && path.startsWith('/') ? '$prefix$path' : null);
    if (raw is! String ||
        raw.length > 2048 ||
        RegExp(r'[\s@%\\?#]').hasMatch(raw) ||
        raw.contains('..')) {
      throw _failure;
    }
    final target = server.service.resolve(raw);
    if (target.scheme != server.service.scheme ||
        target.host != server.service.host ||
        target.port != server.service.port ||
        target.userInfo.isNotEmpty ||
        !target.path.startsWith(prefix) ||
        target.path.length <= prefix.length) {
      throw _failure;
    }
    return target;
  }
}
