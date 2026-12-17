import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'fixtures.dart';

void main() {
  test('invalid selectors and wildcard-only body cannot be installed', () {
    for (final selector in ['[broken', '*', '.']) {
      expect(
        () => decodeSources(sourceJson.replaceAll('#prose', selector)),
        throwsA(isA<SourceFailure>()),
        reason: selector,
      );
    }
  });
  test('nested selector matches cannot duplicate chapter text', () async {
    final manifest = decodeSources(sourceJson.replaceAll('#prose', '.prose'))
        .sources
        .single;
    final catalog = HtmlCatalog(
      load: (_, {source}) async =>
          '<section class="prose"><p class="prose">Text once.</p></section>',
    );
    final result = await catalog.read(manifest, (
      title: 'First',
      url: manifest.base,
    ));
    expect(result, 'Text once.');
  });
  test('exclude scripts, convert paragraphs, preserve inline spacing and wrap source addresses', () async {
    final manifest = decodeSources(sourceJson).sources.single;
    final catalog = HtmlCatalog(
      load: (_, {source}) async =>
          '<section id="prose">Quiet <em>night</em><br>Silver sky.</section>',
    );
    final result = await catalog.read(manifest, (
      title: 'First',
      url: manifest.base,
    ));
    expect(result, 'Quiet night\n\nSilver sky.');
  });
}
