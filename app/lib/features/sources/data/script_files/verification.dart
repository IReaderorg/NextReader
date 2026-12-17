import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';

import '../../domain/source.dart';

const corrupt = SourceFailure(
  'The saved extension does not match the approved file. Install it again.',
);
const badScript = SourceFailure(
  'Expected a non-empty UTF-8 JavaScript file up to 3 MiB.',
);

String _digest(Uint8List bytes) => sha256.convert(bytes).toString();

Future<String> scriptDigest(Uint8List bytes) async => bytes.length > 64 << 10
    ? compute(_digest, bytes, debugLabel: 'Hash extension')
    : _digest(bytes);

String _checkedText(Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > ScriptIdentity.maxBytes) throw badScript;
  final text = utf8.decode(bytes);
  final start = text.trimLeft();
  if (start.isEmpty ||
      start.startsWith('<') ||
      RegExp(r'[\x00-\x08\x0e-\x1f]').hasMatch(text)) {
    throw badScript;
  }
  return text;
}

Future<String> decodeScript(Uint8List bytes) async {
  try {
    return bytes.length > 64 << 10
        ? await compute(_checkedText, bytes, debugLabel: 'Decode extension')
        : _checkedText(bytes);
  } on FormatException {
    throw badScript;
  }
}

Future<String> verifyScript(ScriptIdentity identity, Uint8List bytes) async {
  if (bytes.length != identity.size ||
      await scriptDigest(bytes) != identity.sha256) {
    throw corrupt;
  }
  return decodeScript(bytes);
}
