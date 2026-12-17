import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/repositories/updates.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import '../fixtures.dart';

final _pin = Uri.parse('https://repo.example.org/list.json');
SourceBatch _ln(
  String version, {
  String package = 'Aa',
  String host = 'cdn.example.org',
}) => decodeSources(
  jsonEncode({
    'name': 'Synthetic',
    'version': version,
    'id': package,
    'url': 'https://$host/plugin.js',
    'lang': 'en',
  }),
);

SourceBatch _bundle(int code, {String init = 'initFixture'}) => decodeSources(
  jsonEncode({
    'name': 'Synthetic',
    'version': '2.$code',
    'code': code,
    'id': '3970612267773145070',
    'pkg': 'ireader.synthetic.en',
    'description': '',
    'nsfw': false,
    'file': 'sources-bundle.js',
    'initFunction': init,
    'lang': 'en',
  }),
);

InstalledSource _script(SourceBatch batch) {
  final listing = batch.extensions.single;
  return InstalledSource(
    Source.scripted(
      listing,
      ScriptIdentity(
        url: listing.scriptUrl(_pin),
        size: 10,
        sha256: 'a' * 64,
        origins: ['https://books.example.org'],
      ),
      repository: _pin,
    ),
    _pin,
    true,
  );
}

void main() {
  const find = FindRepositoryUpdates();
  test(
    'selects one strictly newer, origin-compatible rule from its own index',
    () {
      final before = decodeSources(sourceJson).sources.single;
      final newer = sourceJson.replaceFirst('"version": 1', '"version": 2');
      final batch = decodeSources('[$newer,$legadoJson]');
      final one = InstalledSource(before, _pin, false);
      final update = find(_pin, batch, [one]).single;
      expect(update.installed, same(one));
      expect(update.selection.sources.single.version, 2);
      expect(update.selection.extensions, isEmpty);
      expect(update.version, '2');
      expect(find(_pin, decodeSources(sourceJson), [one]), isEmpty);
      expect(
        find(_pin, batch, [
          InstalledSource(before, _pin.resolve('other.json'), true),
        ]),
        isEmpty,
      );
      expect(
        find(_pin, decodeSources(newer.replaceAll('novels.', 'other.')), [one]),
        isEmpty,
      );
    },
  );

  test('compares LNReader dotted versions numerically and preserves the full package identity', () {
    final before = _script(_ln('1.9'));
    expect(_ln('1.10', package: 'BB').extensions.single.id, before.source.id);
    for (final candidate in [
      _ln('1.8'),
      _ln('1.9.0'),
      _ln('dev-3'),
      _ln('2.0', package: 'BB'),
      _ln('2.0', host: 'changed.example.org'),
    ]) {
      expect(find(_pin, candidate, [before]), isEmpty);
    }
    final update = find(_pin, _ln('1.10'), [before]).single;
    expect(update.selection.extensions.single.packageName, 'Aa');
    expect(update.selection.sources, isEmpty);
    expect(update.version, '1.10');
  });

  test(
    'matches a Kotlin/JS update by signed-64 ID, code, package and initializer',
    () {
      final before = _script(_bundle(10));
      expect(find(_pin, _bundle(9), [before]), isEmpty);
      expect(find(_pin, _bundle(11, init: 'initOther'), [before]), isEmpty);
      expect(find(_pin, _bundle(11), [before]).single.version, '2.11');
    },
  );
}
