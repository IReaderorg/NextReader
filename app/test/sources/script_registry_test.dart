import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_store.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:shared_preferences/shared_preferences.dart';

const listingJson =
    '''{"id":"Books_en","name":"Books","version":"2.1.3","lang":"en","url":"https://repo.example.org/books.js","origins":["https://injected.example.org"],"script":"untrusted"}''';
void main() {
  test('Kotlin JS keeps the exact 64-bit source identity, relative bundle and initializer on restart', () async {
    SharedPreferences.setMockInitialValues({});
    final entry = decodeSources(
      '''[{"pkg":"ireader.example.en","name":"Example","id":3970612267773145070,"lang":"en","code":21,"version":"2.21","description":"","nsfw":false,"file":"sources-bundle.js","initFunction":"initExample"}]''',
    ).extensions.single;
    final repo = Uri.parse('https://repo.example.org/v2/js/js-index.min.json');
    final url = repo.resolve('sources-bundle.js');
    final script = ScriptIdentity(
      sha256: 'a' * 64,
      size: 192,
      url: url,
      origins: ['https://read.example.org'],
    );
    final source = Source.scripted(entry, script, repository: repo);
    expect(
      () => Source.scripted(
        entry,
        script,
        repository: Uri.parse('https://wrong.example.org/index.json'),
      ),
      throwsFormatException,
    );
    final store = PreferenceStore();
    await SourceRegistry(store).install([source], repo);
    final record = (await store.load()).single;
    expect(record.source.id, '3970612267773145070');
    expect(record.source.script?.url, url);
    expect(record.source.edition?.initializer, 'initExample');
    expect(record.source.edition?.code, 21);
    expect(record.source.edition?.format, ExtensionFormat.ireaderJs);
  });
  test('repository grants are ignored and only the locally pinned edition survives restart', () async {
    SharedPreferences.setMockInitialValues({});
    final decoded = decodeSources(listingJson);
    expect(decoded.sources, isEmpty);
    final listing = decoded.extensions.single;
    final identity = ScriptIdentity(
      sha256: 'a' * 64,
      size: 100,
      url: listing.files.single,
      origins: ['https://books.example.org', 'https://images.example.org'],
    );
    final edition = Source.scripted(listing, identity);
    final registry = SourceRegistry(PreferenceStore());
    await registry.install([
      edition,
    ], Uri.parse('https://repo.example.org/index.json'));
    await registry.enable(edition.id, false);
    final reopened = SourceRegistry(PreferenceStore());
    await reopened.load();
    final stored = reopened.entries.single;
    expect(stored.enabled, isFalse);
    expect(stored.source.script!.origins, identity.origins);
    expect(stored.source.script!.sha256, identity.sha256);
    expect(stored.source.edition!.packageName, 'Books_en');
    expect(stored.source.id, listing.id);
    expect(stored.source.versionLabel, '2.1.3');
    expect(stored.source.base.origin, identity.origins.first);
    expect(stored.repository?.host, 'repo.example.org');
    expect(stored.source.canSearch, isTrue);
    expect(stored.source.canBrowse, isTrue);
    await reopened.remove(edition.id);
    expect(await PreferenceStore().load(), isEmpty);
  });
}
