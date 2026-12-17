part of 'source_codec.dart';

/// The browser JSON decoder rounds integers above 2^53. Quote numeric id
/// tokens before decoding, skipping escaped characters and entire strings.
/// Leave malformed JSON for the standard decoder to reject.
String _preserveIds(String input) {
  if (!RegExp(r'\d{16}').hasMatch(input)) return input;
  final output = StringBuffer();
  final integer = RegExp(r'\s*:\s*(-?[1-9]\d{15,})(?=\s*[,}])');
  var offset = 0;
  var i = 0;
  while (i < input.length) {
    if (input.codeUnitAt(i++) != 34) continue;
    final start = i - 1;
    while (i < input.length) {
      final c = input.codeUnitAt(i++);
      if (c == 92) {
        i++;
      } else if (c == 34) {
        break;
      }
    }
    if (i > input.length || i - start > 14) continue;
    final match = integer.matchAsPrefix(input, i);
    if (match == null || jsonDecode(input.substring(start, i)) != 'id') {
      continue;
    }
    final value = match[1]!;
    output.write(input.substring(offset, match.end - value.length));
    output.write('"$value"');
    offset = i = match.end;
  }
  if (offset == 0) return input;
  output.write(input.substring(offset));
  return output.toString();
}

String _nativeId(Object? value) {
  final id = _required(value, 20);
  if (!RegExp(r'^-?(0|[1-9]\d*)$').hasMatch(id)) throw const FormatException();
  final exact = BigInt.parse(id);
  if (exact.bitLength > 63) throw const FormatException();
  return exact.toString();
}

String _lnReaderId(String key) {
  var hash = 0;
  for (final unit in key.codeUnits) {
    hash = (hash * 31 + unit).toSigned(32);
  }
  return (1000000000000 + hash.abs()).toString();
}

ExtensionListing? _extension(Json entry) {
  final apk = entry.containsKey('apk');
  final bundle = entry.containsKey('initFunction');
  final lnreader =
      entry.containsKey('url') &&
      !entry.containsKey('baseUrl') &&
      !entry.containsKey('bookSourceUrl');
  if (!apk && !bundle && !lnreader) return null;
  if (apk && bundle) throw const FormatException();
  final name = _required(entry['name'], 100);
  final version = _required(entry['version'], 64);
  if (lnreader && !apk && !bundle) {
    final key = _required(entry['id']);
    final url = sourceUrl(_required(entry['url'], 4096));
    if (!url.path.endsWith('.js') || !RegExp(r'^[\w.-]+$').hasMatch(key)) {
      throw const FormatException();
    }
    return ExtensionListing(
      format: ExtensionFormat.lnreader,
      id: _lnReaderId(key),
      packageName: key,
      name: name,
      version: version,
      language: _optional(entry['lang']) ?? 'und',
      files: [url],
      websiteHint: websiteHint(entry['site']),
      adult: entry['nsfw'] == true || entry['isNsfw'] == true,
    );
  }
  final package = _required(entry['pkg']);
  final code = entry['code'];
  final adult = entry['nsfw'];
  final file = _required(entry[apk ? 'apk' : 'file']);
  final initializer = bundle ? _required(entry['initFunction']) : null;
  if (code is! int ||
      code < 1 ||
      code > 2147483647 ||
      adult is! bool ||
      entry['description'] is! String ||
      !RegExp(r'^\w+(?:\.\w+)+$').hasMatch(package) ||
      !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_. -]+$').hasMatch(file) ||
      file.contains('..') ||
      !file.endsWith(apk ? '.apk' : '.js') ||
      (initializer != null &&
          !RegExp(r'^[a-zA-Z_]\w*$').hasMatch(initializer))) {
    throw const FormatException();
  }
  final value = entry['id'];
  // Unquoted large values that reached JSON decoding came from a decimal or
  // exponent token. The JS backend may already have rounded them.
  if (value is int && value.abs() > 9007199254740991) {
    throw const FormatException();
  }
  return ExtensionListing(
    format: apk ? ExtensionFormat.ireader : ExtensionFormat.ireaderJs,
    id: _nativeId(value is int ? value.toString() : value),
    packageName: package,
    name: name,
    version: version,
    code: code,
    adult: adult,
    language: _required(entry['lang']),
    initializer: initializer,
    files: apk
        ? [
            Uri(path: 'apk/$file'),
            Uri(path: 'jar/${file.substring(0, file.length - 4)}.jar'),
          ]
        : [Uri(path: file)],
  );
}
