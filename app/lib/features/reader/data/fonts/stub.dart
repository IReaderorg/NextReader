import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show ByteData, FontLoader, Uint8List;

import '../../../../bridge/http/http_api.dart' as http_api;
import '../../../../shared/data/bounded_bytes.dart';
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

ReaderFontRepository createRepository() => WebReaderFonts();

/// Server-backed custom reader fonts for `nextreader-server` web mode.
final class WebReaderFonts implements ReaderFontRepository {
  WebReaderFonts({this._pick = _choose, this._register = _registerSystemFont});

  final Future<Stream<List<int>>?> Function() _pick;
  final Future<void> Function(ReaderFont, Uint8List) _register;
  final _loaded = <String>{};
  int _loadedBytes = 0;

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
      final font = verifyTypeface(data);
      await http_api.fontSave(digest: font.digest, data: data);
      await _load(font, data);
      return font;
    } on Object {
      throw _invalid;
    }
  }

  @override
  Future<void> activate(ReaderFont font) async {
    try {
      final bytes = await http_api.fontRead(digest: font.digest);
      if (bytes == null || bytes.length != font.size) throw _invalid;
      final checked = verifyTypeface(bytes);
      if (checked.digest != font.digest || checked.name != font.name) {
        throw _invalid;
      }
      await _load(checked, bytes);
    } on Object {
      throw _invalid;
    }
  }

  @override
  Future<void> collect(ReaderFont? selected) =>
      http_api.fontCollect(keep: [if (selected != null) selected.digest]);
}
