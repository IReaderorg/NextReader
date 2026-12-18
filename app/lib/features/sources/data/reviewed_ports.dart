import '../domain/source.dart';
import 'ports/madara.dart';
import 'ports/kolnovel.dart';
import 'ports/novelfire.dart';
import 'ports/arab_novels.dart';
import 'ports/kays_translations.dart';
import 'ports/wuxia_site_co.dart';
import 'ports/novel_arab.dart';
import 'ports/ranobes.dart';
import 'ports/novels_online.dart';
import 'ports/webnovel.dart';
import 'ports/turkish_archive.dart';
import 'ports/sunovels.dart';
import 'ports/chinese.dart';
import 'ports/opt_in.dart';
import 'ports/paged.dart';
import 'ports/structured.dart';
import 'ports/full.dart';
import 'ports/regional.dart';
import 'ports/public.dart';
import 'ports/standalone.dart';
import 'ports/mtl.dart';
import 'ports/freewebnovel.dart';
import 'ports/readwn.dart';

/// Independent, fixed rules verified against the IReader-extensions contracts.
/// See docs/extension-compatibility.md and tool/sources/check_ports.dart.
/// The repository supplies identity only. No executable URLs, headers or
/// selectors from a repository entry become part of a reviewed port.
Source? reviewedPort(ExtensionListing entry) {
  if (entry.format != ExtensionFormat.ireader || entry.files.isEmpty) {
    return null;
  }
  if (entry.adult) {
    return OptInSource.reviewed(entry) ?? TurkishSource.reviewed(entry);
  }
  final identity = (
    entry.packageName,
    entry.id,
    entry.code,
    entry.version,
    entry.language,
    entry.name,
    entry.files.first.path,
  );
  return switch (identity) {
    (
      'ireader.mydramanovel.en',
      '6394637986413384415',
      3,
      '2.3',
      'en',
      'MyDramaNovel',
      'apk/ireader-en-mydramanovel-v2.3.apk',
    ) =>
      _drama(entry),
    (
      'ireader.noveldeglace.fr',
      '4140598854940859954',
      2,
      '2.2',
      'fr',
      'NovelDeGlace',
      'apk/ireader-fr-noveldeglace-v2.2.apk',
    ) =>
      _glace(entry),
    _ =>
      MadaraSource.reviewed(entry) ??
          ReadWnSource.reviewed(entry) ??
          MtlSource.reviewed(entry) ??
          AllNovelSource.reviewed(entry) ??
          WbNovelSource.reviewed(entry) ??
          PublicSource.reviewed(entry) ??
          RegionalSource.reviewed(entry) ??
          FullSource.reviewed(entry) ??
          StructuredSource.reviewed(entry) ??
          PagedSource.reviewed(entry) ??
          ChineseSource.reviewed(entry) ??
          Sunovels.reviewed(entry) ??
          WebnovelSource.reviewed(entry) ??
          OnlineNovels.reviewed(entry) ??
          Novelfire.reviewed(entry) ??
          KolNovel.reviewed(entry) ??
          ArabNovels.reviewed(entry) ??
          KaysTranslations.reviewed(entry) ??
          WuxiaSiteCo.reviewed(entry) ??
          NovelArab.reviewed(entry) ??
          Ranobes.reviewed(entry) ??
          FreeWebNovel.reviewed(entry),
  };
}

Source _drama(ExtensionListing entry) {
  const index = CatalogRules(
    '/novels/',
    '.td-ct-wrap a.td-ct-item[href]',
    '.td-ct-item-name',
    'self',
    null,
    localSearch: true,
    resultLimit: 1000,
  );
  return Source(
    id: entry.id,
    name: entry.name,
    base: Uri.https('mydramanovel.com', '/'),
    version: entry.code!,
    language: entry.language,
    edition: entry,
    browse: index,
    search: index,
    details: const DetailRules('.tdb-title-text', byline: 'Author:'),
    summary: '.tdb_category_description p',
    toc: null,
    chapters: const ChapterRules(
      '.td-big-grid-flex .entry-title a[href], .tdb_loop_2 .entry-title a[href]',
      'self',
      'self',
      false,
      nextWithinBook: '.page-nav a[aria-label=next-page]',
    ),
    content: '.tdb_single_content p, .td-post-content p',
  );
}

Source _glace(ExtensionListing entry) {
  // The upstream search path redirects. Filter the same one-page series
  // catalog locally so search terms never leave the device.
  const index = CatalogRules(
    '/roman/',
    'article',
    'h2',
    'h2 > a',
    null,
    localSearch: true,
  );
  return Source(
    id: entry.id,
    name: entry.name,
    base: Uri.https('noveldeglace.com', '/'),
    version: entry.code!,
    language: entry.language,
    edition: entry,
    browse: index,
    search: index,
    details: const DetailRules(
      'div.entry-content > div > strong',
      author: 'div.romans > div.project-large > div.su-row > div.su-column.su-column-size-3-4 > div > div:nth-child(3) > strong',
    ),
    summary: 'div[data-title=Synopsis]',
    toc: null,
    // A chapter section can hold multiple separately linked parts.
    chapters: const ChapterRules('.chpt a[href]', 'self', 'self', false),
    content: '.chapter-content p',
  );
}

Map<String, String> requestHeaders(Source? source, [Uri? target]) {
  final entry = source?.edition;
  if (entry == null) return const {};
  final approved = reviewedPort(entry);
  if (approved == null ||
      approved.base.origin != source!.base.origin ||
      approved.id != source.id) {
    return const {};
  }
  if (approved is MadaraSource) return approved.headers;
  if (approved is PagedSource && approved.name == 'Realmnovel') {
    return {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
      'Referer': approved.base.origin,
      'Accept':
          'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'ar-SA,ar;q=0.9,en;q=0.8',
      'Cache-Control': 'no-cache',
    };
  }
  if (approved is WebnovelSource && !approved.modern) {
    return const {
      'User-Agent': 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36',
      'Cache-Control': 'max-age=0',
    };
  }
  if (approved is WebnovelSource ||
      approved is KolNovel ||
      approved is Sunovels ||
      approved is PagedSource && approved.name == 'NovelGecesi') {
    return const {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
      'Cache-Control': 'max-age=0',
    };
  }
  if (approved is WuxiaSiteCo ||
      approved is MtlSource ||
      approved is StructuredSource && approved.name == 'LightNovelsMe' ||
      approved is FullSource && approved.counted) {
    return pixelHeaders(approved.base);
  }
  // SourceFactory.requestBuilder defaults, with reviewed desktop overrides.
  const mobile =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/136.0.6478.71 Mobile Safari/537.36';
  const desktop =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36';
  return {
    if (approved is StructuredSource && approved.apiMarker(target))
      'X-App-Request': 'true',
    'User-Agent':
        const {
          'ireader.noveldeglace.fr',
          'ireader.chireads.fr',
        }.contains(entry.packageName)
        ? desktop
        : mobile,
    'Cache-Control': 'max-age=0',
  };
}
