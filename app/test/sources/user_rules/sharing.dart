import 'dart:convert';

import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/user_source.dart';

import 'compatibility.dart' show check, example;

void main() {
  final source =
      decodeSources(jsonEncode({...example, 'bookSourceName': 'کتاب 📚'}))
              .sources
              .single
          as UserSource;
  final saved =
      decodeSources(encodeSources([source])).sources.single as UserSource;
  final json = encodeUserRule(saved, enabled: true);
  final shared = jsonDecode(json) as Map<String, dynamic>;
  check(
    shared['enabled'] == true &&
        shared['lang'] == 'fa' &&
        shared['bookSourceName'] == 'کتاب 📚',
    'original identity',
  );
  check(
    shared['bookSourceComment'] == 'Personal rules' &&
        shared['bookSourceGroup'] == 'Stories',
    'metadata',
  );
  check(
    shared['searchUrl'] == example['searchUrl'] &&
        shared['exploreUrl'] == example['exploreUrl'],
    'template placeholders',
  );
  for (final key in [
    'ruleSearch',
    'ruleToc',
    'ruleBookInfo',
    'ruleContent',
    'ruleExplore',
  ]) {
    final exported = shared[key] as Map<String, dynamic>;
    for (final entry in (example[key] as Map<String, Object>).entries) {
      if (entry.value == '') continue;
      final actual = exported[entry.key];
      String normal(Object? value) =>
          value.toString().replaceFirst('@css:', '').replaceFirst('@text', '');
      check(
        normal(actual) == normal(entry.value),
        'roundtrip $key ${entry.key}',
      );
    }
  }
  final uri = userSourceLink(saved, enabled: true);
  check(uri.startsWith('ireader://source?data='), 'share format');
  final imported = decodeSources(uri).sources.single as UserSource;
  check(
    imported.initiallyEnabled && imported.name == saved.name,
    'share import',
  );
  final raw = base64Encode([...utf8.encode(json), 0, 0]);
  check(
    decodeSources('ireader://source?data=$raw').sources.single.name ==
        saved.name,
    'legacy zero padding',
  );
  for (final url in [
    'ireader://source?data=bad',
    'ireader://source?data=£',
    'ireader://source?data=$raw&more=1',
    'ireader://source?data=${base64Encode(utf8.encode('{"sources":[]}'))}',
  ]) {
    try {
      decodeSources(url);
      throw StateError('unexpected share link accepted');
    } on SourceFailure {
      continue;
    }
  }
}
