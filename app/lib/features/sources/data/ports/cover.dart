import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'madara.dart';

/// Extract an inert candidate only from a reviewed site's designated field.
Uri? listingCover(Source source, Element item, Uri page) {
  if (source is MadaraSource) {
    return _image(source, page, item.querySelector('img'), const [
      'data-src',
      'src',
    ]);
  }
  if (source.edition?.packageName == 'ireader.noveldeglace.fr') {
    return _image(source, page, item.querySelector('img'), const ['src']);
  }
  return null;
}

Uri? detailCover(Source source, Document doc, Uri page) {
  if (source is MadaraSource) {
    return _image(
      source,
      page,
      doc.querySelector('div.summary_image a img'),
      const ['src', 'data-src'],
    );
  }
  return switch (source.edition?.packageName) {
    'ireader.mydramanovel.en' => _image(
      source,
      page,
      doc.querySelector('.td-module-thumb span[data-img-url]'),
      const ['data-img-url'],
    ),
    'ireader.noveldeglace.fr' => _image(
      source,
      page,
      doc.querySelector('.su-row > div > div > img'),
      const ['src'],
    ),
    _ => null,
  };
}

Uri? _image(
  Source source,
  Uri page,
  Element? element,
  List<String> attributes,
) {
  if (element == null) return null;
  for (final attr in attributes) {
    final raw = element.attributes[attr]?.trim();
    if (raw == null ||
        raw.isEmpty ||
        raw.contains('#') ||
        raw.toLowerCase().startsWith('data:')) {
      continue;
    }
    try {
      return sourceUrl(raw, base: page, origin: source.base);
    } on FormatException {
      continue;
    }
  }
  return null;
}
