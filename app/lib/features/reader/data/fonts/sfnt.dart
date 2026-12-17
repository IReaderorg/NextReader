import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;

import '../../domain/reader_font.dart';

const _bad = ReaderFontFailure();

/// Preflight standalone SFNT files before Flutter sees any bytes. Full glyph
/// interpretation remains the platform font engine's responsibility.
ReaderFont verifyTypeface(Uint8List bytes) {
  if (bytes.length > ReaderFont.maxBytes ||
      bytes.length < 12 ||
      bytes.length % 4 != 0) {
    throw _bad;
  }
  try {
    final file = ByteData.sublistView(bytes);
    final version = file.getUint32(0);
    const truetype = 0x00010000;
    const opentype = 0x4f54544f;
    if (version != truetype && version != opentype) throw _bad;
    final count = file.getUint16(4);
    if (count < 8 || count > 128 || 12 + count * 16 > bytes.length) throw _bad;
    final selector = count.bitLength - 1;
    final range = 16 << selector;
    if (file.getUint16(6) != range ||
        file.getUint16(8) != selector ||
        file.getUint16(10) != 16 * count - range) {
      throw _bad;
    }
    final tables = <String, ByteData>{};
    final offsets = <(int, int)>[];
    var prior = 0;
    for (var i = 0; i < count; i++) {
      final at = 12 + 16 * i;
      final tag = file.getUint32(at);
      if (tag <= prior) throw _bad;
      prior = tag;
      final key = String.fromCharCodes(bytes, at, at + 4);
      if (key.codeUnits.any((c) => c < 32 || c > 126)) throw _bad;
      final start = file.getUint32(at + 8);
      final length = file.getUint32(at + 12);
      if (start < 12 + 16 * count ||
          start % 4 != 0 ||
          length == 0 ||
          start + length > bytes.length) {
        throw _bad;
      }
      offsets.add((start, start + length));
      tables[key] = ByteData.sublistView(bytes, start, start + length);
    }
    offsets.sort((a, b) => a.$1.compareTo(b.$1));
    for (var i = 1; i < offsets.length; i++) {
      if (offsets[i].$1 < offsets[i - 1].$2) throw _bad;
    }

    ByteData table(String key, int minimum) {
      final part = tables[key];
      if (part == null || part.lengthInBytes < minimum) throw _bad;
      return part;
    }

    final head = table('head', 54);
    final units = head.getUint16(18);
    if (head.getUint32(0) != truetype ||
        head.getUint32(12) != 0x5f0f3cf5 ||
        units < 16 ||
        units > 16384 ||
        head.getInt16(52) != 0) {
      throw _bad;
    }
    final maxp = table('maxp', version == truetype ? 32 : 6);
    if (maxp.getUint32(0) != (version == truetype ? truetype : 0x5000)) {
      throw _bad;
    }
    final glyphs = maxp.getUint16(4);
    final widthCount = table('hhea', 36).getUint16(34);
    if (widthCount < 1 || widthCount > glyphs) throw _bad;
    table('hmtx', widthCount * 4 + (glyphs - widthCount) * 2);
    table('OS/2', 68);
    table('post', 32);
    if (version == truetype) {
      final format = head.getInt16(50);
      if (format != 0 && format != 1) throw _bad;
      final loca = table('loca', (glyphs + 1) * (format == 0 ? 2 : 4));
      final outlines = table('glyf', 1);
      var previous = 0;
      for (var i = 0; i <= glyphs; i++) {
        final current = format == 0
            ? loca.getUint16(i * 2) * 2
            : loca.getUint32(i * 4);
        if (current > outlines.lengthInBytes ||
            current < previous ||
            (i == 0 && current != 0) ||
            (current != previous && current - previous < 10)) {
          throw _bad;
        }
        previous = current;
      }
    } else {
      final extended = tables.containsKey('CFF2');
      final cff = table(extended ? 'CFF2' : 'CFF ', extended ? 5 : 4);
      final header = cff.getUint8(2);
      if (cff.getUint8(0) != (extended ? 2 : 1) ||
          header < (extended ? 5 : 4) ||
          header >= cff.lengthInBytes) {
        throw _bad;
      }
      if (extended) {
        final length = cff.getUint16(3);
        if (length == 0 || header + length > cff.lengthInBytes) throw _bad;
      } else if (cff.getUint8(3) < 1 || cff.getUint8(3) > 4) {
        throw _bad;
      }
    }
    _characterMap(table('cmap', 12));
    final name = _fontName(table('name', 18));
    int sum(int start, int length, {bool header = false}) {
      var result = 0;
      for (var offset = 0; offset < length; offset += 4) {
        if (header && offset == 8) continue;
        result = (result + file.getUint32(start + offset)) & 0xffffffff;
      }
      return result;
    }

    for (var i = 0; i < count; i++) {
      final at = 12 + 16 * i;
      final actual = sum(
        file.getUint32(at + 8),
        file.getUint32(at + 12),
        header: file.getUint32(at) == 0x68656164,
      );
      if (actual != file.getUint32(at + 4)) throw _bad;
    }
    if (sum(0, bytes.length) != 0xb1b0afba) throw _bad;
    return ReaderFont.restore({
          'digest': sha256.convert(bytes).toString(),
          'name': name,
          'size': bytes.length,
        }) ??
        (throw _bad);
  } on RangeError {
    throw _bad;
  }
}

void _characterMap(ByteData map) {
  final count = map.getUint16(2);
  if (map.getUint16(0) != 0 ||
      count < 1 ||
      count > 256 ||
      4 + count * 8 > map.lengthInBytes) {
    throw _bad;
  }
  var unicode = false;
  for (var i = 0; i < count; i++) {
    final at = 4 + i * 8;
    final start = map.getUint32(at + 4);
    if (start < 4 + count * 8 || start + 4 > map.lengthInBytes) throw _bad;
    final format = map.getUint16(start);
    final length = switch (format) {
      0 || 2 || 4 || 6 => map.getUint16(start + 2),
      8 || 10 || 12 || 13 => map.getUint32(start + 4),
      14 => map.getUint32(start + 2),
      _ => throw _bad,
    };
    if (length < 6 || start + length > map.lengthInBytes) throw _bad;
    if (format == 4) {
      final segments = map.getUint16(start + 6);
      if (segments < 2 || segments.isOdd || length < 16 + 4 * segments) {
        throw _bad;
      }
    } else if (format == 12 || format == 13) {
      if (length < 16 || 16 + 12 * map.getUint32(start + 12) > length) {
        throw _bad;
      }
    }
    final platform = map.getUint16(at);
    final encoding = map.getUint16(at + 2);
    if ((platform == 0 || platform == 3 && (encoding == 1 || encoding == 10)) &&
        format != 14) {
      unicode = true;
    }
  }
  if (!unicode) throw _bad;
}

String _fontName(ByteData names) {
  final records = names.getUint16(2);
  final base = names.getUint16(4);
  if (names.getUint16(0) > 1 ||
      records > 4096 ||
      base < 6 + 12 * records ||
      base > names.lengthInBytes) {
    throw _bad;
  }
  var score = 0;
  String? selected;
  for (var i = 0; i < records; i++) {
    final at = 6 + 12 * i;
    final length = names.getUint16(at + 8);
    final offset = base + names.getUint16(at + 10);
    if (offset + length > names.lengthInBytes) throw _bad;
    final platform = names.getUint16(at);
    final type = names.getUint16(at + 6);
    if ((platform != 0 && platform != 3) ||
        (type != 1 && type != 4 && type != 16) ||
        length == 0 ||
        length.isOdd ||
        length > 192) {
      continue;
    }
    final rank =
        (names.getUint16(at + 4) == 0x409 ? 4 : 0) +
        (type == 4
            ? 3
            : type == 16
            ? 2
            : 1);
    if (rank <= score) continue;
    final label = String.fromCharCodes([
      for (var p = offset; p < offset + length; p += 2) names.getUint16(p),
    ]);
    if (label.runes.any((c) => c >= 0xd800 && c <= 0xdfff)) continue;
    selected = label;
    score = rank;
  }
  return selected ?? (throw _bad);
}
