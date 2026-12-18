import 'package:html/dom.dart';

import '../../domain/source.dart';
import '../../domain/user_source.dart';
import 'madara.dart';
import 'archive.dart';
import 'full.dart';
import 'regional.dart';
import 'public.dart';
import 'standalone.dart';
import 'mtl.dart';
import 'freewebnovel.dart';
import 'readwn.dart';

Uri? _customImage(
  UserSource source,
  Uri page,
  String? field,
  Element? Function(String) find,
) {
  if (field == null) return null;
  for (final candidate in field.split('||')) {
    final pair = candidate.split('@');
    final uri = _image(source, page, find(pair.first), [pair.last]);
    if (uri != null) return uri;
  }
  return null;
}

/// Extract an inert candidate from a designated field on the approved website.
Uri? listingCover(
  Source source,
  Element item,
  Uri page, {
  CatalogRules? rules,
}) {
  if (source is UserSource) {
    return _customImage(
      source,
      page,
      identical(rules, source.search)
          ? source.searchCover
          : source.exploreCover,
      (selector) => selector == 'self' ? item : item.querySelector(selector),
    );
  }
  if (source is ArchiveSource) {
    return _image(
      source,
      page,
      source.thumbnail(item),
      source.listingImageFields(page),
    );
  }
  if (source is FullSource) {
    return _image(source, page, item.querySelector(source.listImage), const [
      'src',
    ]);
  }
  if (source is RegionalSource) {
    return source.listImage.isEmpty
        ? null
        : _image(source, page, item.querySelector(source.listImage), const [
            'data-src',
            'data-lazy-src',
            'src',
          ]);
  }
  if (source is PublicSource) {
    return _image(source, page, item.querySelector(source.listImage), const [
      'src',
    ]);
  }
  if (source is MtlSource) {
    return _image(source, page, item.querySelector('amp-img.list-img'), const [
      'src',
    ]);
  }
  if (source is FreeWebNovel) {
    return _image(source, page, item.querySelector('div.pic img'), const [
      'src',
    ]);
  }
  if (source is WbNovelSource) {
    return _image(source, page, item.querySelector('a img'), const ['src']);
  }
  if (source is MadaraSource ||
      source is ReadWnSource ||
      source is AllNovelSource) {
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
  if (source is UserSource) {
    return _customImage(source, page, source.detailCover, doc.querySelector);
  }
  if (source is ArchiveSource) {
    return _image(
      source,
      page,
      doc.querySelector(source.detailImage),
      source.imageFields,
    );
  }
  if (source is FullSource) {
    return _image(source, page, doc.querySelector(source.detailImage), const [
      'src',
    ]);
  }
  if (source is RegionalSource) {
    return _image(source, page, doc.querySelector(source.detailImage), const [
      'data-src',
      'data-lazy-src',
      'src',
      'content',
    ]);
  }
  if (source is PublicSource) {
    return _image(
      source,
      page,
      doc.querySelector(source.detailImage),
      source.details is MetaDetails ? const ['content'] : const ['src'],
    );
  }
  if (source is MtlSource) {
    return _image(source, page, doc.querySelector('div.nov-head img'), const [
      'src',
    ]);
  }
  if (source is FreeWebNovel) {
    return _image(
      source,
      page,
      doc.querySelector('div.m-book1 div.pic img'),
      const ['src'],
    );
  }
  if (source is ReadWnSource) {
    return _image(source, page, doc.querySelector('figure.cover > img'), const [
      'data-src',
    ]);
  }
  if (source is WbNovelSource) {
    return _image(
      source,
      page,
      doc.querySelector('.summary_image a img'),
      const ['src'],
    );
  }
  if (source is AllNovelSource) {
    return _image(
      source,
      page,
      doc.querySelector('.books .book img, .book img, .book-info img'),
      const ['data-src', 'src'],
    );
  }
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
