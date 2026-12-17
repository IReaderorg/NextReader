import 'package:html/dom.dart';

import '../../domain/source.dart';
import 'madara.dart';
import 'opt_in.dart';
import 'paged.dart';
import 'full.dart';
import 'regional.dart';
import 'public.dart';
import 'standalone.dart';
import 'mtl.dart';
import 'freewebnovel.dart';
import 'readwn.dart';

/// Extract an inert candidate only from a reviewed site's designated field.
Uri? listingCover(Source source, Element item, Uri page) {
  if (source is OptInSource) {
    final card = source.name == 'ReadNovelFull' ? item.parent ?? item : item;
    return _image(source, page, card.querySelector(source.listImage), const [
      'data-src',
      'src',
    ]);
  }
  if (source is PagedSource) {
    return _image(source, page, item.querySelector(source.listImage), const [
      'src',
    ]);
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
  if (source is OptInSource) {
    return _image(source, page, doc.querySelector(source.detailImage), const [
      'data-src',
      'src',
      'content',
    ]);
  }
  if (source is PagedSource) {
    return _image(source, page, doc.querySelector(source.detailImage), const [
      'src',
      'content',
    ]);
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
