import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/data/script_files/script_files.dart';
import 'package:nextreader/features/sources/data/script_files/site_hints.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/data/source_store.dart';
import 'package:nextreader/features/sources/domain/install_script.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/presentation/script_review.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'extension_fixtures.dart';
import 'install_script_test.dart' show Cache;
import 'registry.dart' show MemoryStore;

void main() {
  test('website suggestions are public origins, never arbitrary index grants, URLs with credentials, or private hosts', () {
    final listing = decodeSources(lnReaderIndexEntry).extensions.single;
    expect(listing.websiteHint, 'https://novgo.net');
    for (final site in [
      'http://book.example.org',
      'https://127.0.0.1/',
      'https://name@book.example.org',
      'https://book.example.org:9090',
      'https://a.internal',
      'https://reader.example.org/?session=secret',
    ]) {
      expect(
        decodeSources(
          lnReaderIndexEntry.replaceFirst('https://novgo.net/', site),
        ).extensions.single.websiteHint,
        isNull,
      );
    }
    final found = scriptSites(
      utf8.encode("""
    this.site = 'https://books.example.org/';
    baseUrl:'https://other.example.org/path';
    unrelated = 'https://random.example.org';
    const BASE_URL="https://books.example.org";
    let site='https://127.0.0.1/';
    let site='https://user@bad.example.org';
    const baseUrl='https://bad.example.org:443';
    const baseUrl = 'https://bad.example.org/'+dynamic;
    let baseUrl='https://test.local'
  """),
    );
    expect(found, ['https://books.example.org', 'https://other.example.org']);
  });
  test(
    'a flagged LNReader listing stays hidden after restoring its grant',
    () async {
      SharedPreferences.setMockInitialValues({});
      final listing = decodeSources(
        lnReaderIndexEntry.replaceFirst('{"id"', '{"nsfw":true,"id"'),
      ).extensions.single;
      final registry = SourceRegistry(PreferenceStore());
      expect(listing.adult, isTrue);
      await registry.setShowAdult(true);
      final installer = InstallScript(
        registry,
        Cache(),
        digest: scriptDigest,
        available: () async => true,
      );
      final review = await installer.review(listing, null);
      await installer.approve(review, ['https://books.example.org']);
      await registry.setShowAdult(false);
      final reopened = SourceRegistry(PreferenceStore());
      await reopened.load();
      expect(reopened.entries, isEmpty);
      await reopened.setShowAdult(true);
      expect(reopened.entries.single.source.edition!.adult, isTrue);
    },
  );
  testWidgets(
    'publisher and file hints require explicit selection and consent, adding another site clears consent',
    (tester) async {
      tester.view.physicalSize = const Size(340, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final listing = decodeSources(lnReaderIndexEntry).extensions.single;
      final registry = SourceRegistry(MemoryStore());
      final cache = Cache()
        ..bytes = utf8.encode("this.site='https://books.example.org';");
      final installer = InstallScript(
        registry,
        cache,
        digest: scriptDigest,
        available: () async => true,
        inspectSites: (data) async => scriptSites(data),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => reviewExtension(
                  context,
                  listing: listing,
                  repository: null,
                  installer: installer,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String text) async {
        final entry = text.startsWith('https://')
            ? find.descendant(
                of: find.bySubtype<TextButton>(),
                matching: find.text(text),
              )
            : find.text(text).last;
        await tester.ensureVisible(entry);
        await tester.pumpAndSettle();
        await tester.tap(entry);
        await tester.pumpAndSettle();
      }

      await tap('Open');
      await tap('Download for review');
      await tester.drag(find.byType(ListView).last, const Offset(0, -440));
      await tester.pumpAndSettle();
      String value() => tester
          .widget<TextField>(find.byKey(const Key('approved-sites')))
          .controller!
          .text;
      expect(value(), isEmpty);
      expect(registry.entries, isEmpty);
      await tap('https://novgo.net');
      expect(value(), 'https://novgo.net');
      await tap('I trust this publisher and approve these sites');
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isTrue,
      );
      await tap('https://books.example.org');
      expect(value(), 'https://novgo.net\nhttps://books.example.org');
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      expect(cache.saves, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
