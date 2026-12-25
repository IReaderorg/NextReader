import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/wire.dart' as wire;
import '../../../bridge/protected_providers.dart' as protected;
import '../../../bridge/engine.dart';
import '../../../bridge/picked_file.dart';
import '../domain/art_generation.dart';

Future<bool> saveGeneratedArtwork(Uint8List bytes) async {
  try {
    return await const DocumentSaver().artwork(bytes);
  } catch (_) {
    throw ArtGenerationFailure.save;
  }
}

final class EngineArtworkGenerator implements ArtworkGenerator {
  String? _pending;

  @override
  Future<List<ArtworkModel>> models() async {
    await ensureEngine();
    return (await api.artModels()).map(_model).toList(growable: false);
  }

  ArtworkModel _model(wire.ArtModel m) => (
    provider: m.provider,
    address: m.address,
    id: m.id,
    label: m.label,
    requiresKey: m.requiresKey,
    discoverable: m.discoverable,
  );

  @override
  Future<List<ArtworkModel>> availableModels({
    required String secret,
    required bool approved,
  }) async {
    if (!approved || kIsWeb || secret.isEmpty) {
      throw ArtGenerationFailure.invalid;
    }
    await ensureEngine();
    try {
      final rows = await protected.artAvailableModels(
        secret: secret,
        approved: approved,
      );
      return rows.map(_model).toList(growable: false);
    } catch (error) {
      final code = error is StateError ? error.message : error.toString();
      throw switch (code) {
        'art.busy' => ArtGenerationFailure.busy,
        'art.invalid' => ArtGenerationFailure.invalid,
        _ => ArtGenerationFailure.provider,
      };
    }
  }

  @override
  Future<String> prompt({
    required String address,
    required String character,
    required String book,
    required String style,
    required String input,
  }) async {
    try {
      await ensureEngine();
      return await api.artPrompt(
        address: address,
        character: character,
        book: book,
        style: style,
        input: input,
      );
    } catch (_) {
      throw ArtGenerationFailure.invalid;
    }
  }

  @override
  Future<Uint8List> submit({
    required String address,
    required String model,
    required String prompt,
    required String secret,
  }) async {
    if (_pending != null) throw ArtGenerationFailure.busy;
    if (kIsWeb && secret.isNotEmpty) throw ArtGenerationFailure.invalid;
    final random = Random.secure();
    final id = _pending = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    try {
      await ensureEngine();
      if (_pending != id) throw ArtGenerationFailure.cancelled;
      final bytes = secret.isEmpty
          ? await api.artGenerate(
              address: address,
              model: model,
              prompt: prompt,
              approved: true,
              requestId: id,
            )
          : await protected.artGenerateAuthenticated(
              address: address,
              model: model,
              prompt: prompt,
              approved: true,
              requestId: id,
              secret: secret,
            );
      if (_pending != id) throw ArtGenerationFailure.cancelled;
      return bytes;
    } on ArtGenerationFailure {
      rethrow;
    } catch (error) {
      if (_pending != id) throw ArtGenerationFailure.cancelled;
      final code = error is StateError ? error.message : error.toString();
      throw switch (code) {
        'art.invalid' => ArtGenerationFailure.invalid,
        'art.busy' => ArtGenerationFailure.busy,
        'art.image' => ArtGenerationFailure.image,
        'art.cancelled' => ArtGenerationFailure.cancelled,
        _ => ArtGenerationFailure.provider,
      };
    } finally {
      if (_pending == id) _pending = null;
    }
  }

  @override
  void cancel() {
    final id = _pending;
    if (id == null) return;
    _pending = null;
    unawaited(_cancel(id));
  }

  Future<void> _cancel(String id) async {
    try {
      await api.artCancel(requestId: id);
    } catch (_) {
      // Discard any late response even if the worker has already finished.
    }
  }
}
