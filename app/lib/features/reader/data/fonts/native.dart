import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:path_provider/path_provider.dart';

import '../../../../shared/data/bounded_bytes.dart';
import '../../../../shared/data/managed_blobs.dart';
import '../../domain/reader_font.dart';
import 'sfnt.dart';

const _invalid = ReaderFontFailure();

Future<Stream<List<int>>?> _choose() async {
  final file = await FilePicker.pickFile(
    type: FileType.custom,
    allowedExtensions: const ['ttf', 'otf'],
  );
  return file?.readAsByteStream();
}

Future<void> _registerSystemFont(ReaderFont font, Uint8List bytes) async {
  final file =
      bytes.offsetInBytes == 0 && bytes.length == bytes.buffer.lengthInBytes
      ? bytes
      : Uint8List.fromList(bytes);
  final loader = FontLoader(font.family)
    ..addFont(Future.value(ByteData.sublistView(file)));
  await loader.load();
}

String _digest(Uint8List bytes) => sha256.convert(bytes).toString();
Future<bool> _matches(String digest, Uint8List bytes) async =>
    await compute(_digest, bytes, debugLabel: 'Check reader font') == digest;

ReaderFontRepository createRepository() =>
    NativeReaderFonts(support: getApplicationSupportDirectory);

final class NativeReaderFonts implements ReaderFontRepository {
  NativeReaderFonts({
    required Future<Directory> Function() support,
    this._pick = _choose,
    this._register = _registerSystemFont,
  }) : _files = ManagedBlobs<ReaderFontFailure>(
         support: support,
         directory: 'reader-fonts-v1',
         suffix: 'nrf',
         label: 'font',
         maxBytes: ReaderFont.maxBytes,
         corrupt: _invalid,
         unavailable: _invalid,
       );
  final ManagedBlobs<ReaderFontFailure> _files;
  final Future<Stream<List<int>>?> Function() _pick;
  final Future<void> Function(ReaderFont, Uint8List) _register;
  final _loaded = <String>{};
  int _loadedBytes = 0;

  // Flutter registers a face for the process lifetime. Bound both retained
  // bytes and registration count even across repeated import/remove cycles.
  Future<void> _load(ReaderFont font, Uint8List bytes) async {
    if (_loaded.contains(font.digest)) return;
    if (_loaded.length >= 32 || _loadedBytes + font.size > 64 * 1024 * 1024) {
      throw _invalid;
    }
    await _register(font, bytes);
    _loaded.add(font.digest);
    _loadedBytes += font.size;
  }

  @override
  Future<ReaderFont?> importFont() async {
    try {
      final stream = await _pick();
      if (stream == null) return null;
      final data = await readBoundedBytes(
        stream,
        maxBytes: ReaderFont.maxBytes,
        overflow: _invalid,
      );
      final font = await compute(
        verifyTypeface,
        data,
        debugLabel: 'Inspect selected typeface',
      );
      await _files.save(font.digest, data, (copy) async {
        if (!await _matches(font.digest, copy)) throw _invalid;
        await _load(font, copy);
      });
      return font;
    } on Object {
      throw _invalid;
    }
  }

  @override
  Future<void> activate(ReaderFont font) =>
      _files.read(font.digest, (bytes) async {
        if (bytes.length != font.size) throw _invalid;
        final checked = await compute(
          verifyTypeface,
          bytes,
          debugLabel: 'Inspect saved typeface',
        );
        if (checked.digest != font.digest || checked.name != font.name) {
          throw _invalid;
        }
        await _load(checked, bytes);
      });

  @override
  Future<void> collect(ReaderFont? selected) =>
      _files.collect({if (selected != null) selected.digest}, _matches);
}
