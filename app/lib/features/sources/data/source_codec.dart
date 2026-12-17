import 'dart:convert';

import 'package:html/dom.dart';

import '../domain/source.dart';
import 'reviewed_ports.dart';
import 'script_files/site_hints.dart';

part 'extension_index.dart';

typedef Json = Map<String, Object?>;
const maxManifestBytes = 1024 * 1024;

SourceBatch decodeSources(String raw) {
  if (raw.length > maxManifestBytes ||
      utf8.encode(raw).length > maxManifestBytes) {
    throw const SourceFailure('A source file must be 1 MB or smaller.');
  }
  final Object? value;
  try {
    value = jsonDecode(_preserveIds(raw));
  } on FormatException {
    throw const SourceFailure('Select a JSON source or repository index.');
  }
  final items = switch (value) {
    {'sources': final List<Object?> items} => items,
    final List<Object?> entries => entries,
    _ => [value],
  };
  if (items.length > 500) {
    throw const SourceFailure('Use an index with at most 500 entries.');
  }
  final sources = <String, Source>{};
  final extensions = <ExtensionListing>[];
  final packages = <(ExtensionFormat, String)>{};
  final ids = <(ExtensionFormat, String)>{};
  for (final entry in items.whereType<Json>()) {
    try {
      if (_extension(entry) case final listing?) {
        final package = (listing.format, listing.packageName);
        final id = (listing.format, listing.id);
        if (packages.contains(package) ||
            (listing.format != ExtensionFormat.lnreader && ids.contains(id))) {
          continue;
        }
        packages.add(package);
        ids.add(id);
        final port = reviewedPort(listing);
        if (port == null) {
          extensions.add(listing);
        } else {
          // Prefer the reviewed identity over a conflicting raw declaration.
          sources[port.id] = port;
        }
        continue;
      }
      final source = _parse(
        entry.containsKey('bookSourceUrl') ? _legado(entry) : entry,
      );
      sources.putIfAbsent(source.id, () => source);
    } on FormatException {
      continue;
    }
  }
  if (sources.isEmpty && extensions.isEmpty) {
    throw const SourceFailure(
      'No valid entries found. Check the JSON rules or extension index.',
    );
  }
  return (
    sources: sources.values.toList(),
    extensions: List.unmodifiable(extensions),
    rejected: items.length - sources.length - extensions.length,
  );
}

String _required(Object? value, [int limit = 180]) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > limit ||
      value.contains(RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]'))) {
    throw const FormatException();
  }
  return value.trim();
}

String _css(Object? value) {
  final selector = _required(value);
  if (!RegExp(r'''^[a-zA-Z0-9_#\-.>\[\]=* "'\u00C0-\uFFFF]+$''')
          .hasMatch(selector) ||
      !RegExp(r'[a-zA-Z0-9_\u00c0-\uffff]').hasMatch(selector) ||
      selector.split(RegExp(r'[ >]+')).length > 8) {
    throw const FormatException();
  }
  Document().querySelector(selector);
  return selector;
}

String? _optionalCss(Object? value) => value == null ? null : _css(value);
String? _optional(Object? value) => value == null ? null : _required(value);

Source _parse(Json map) {
  final id = _required(map['id'], 96);
  if (!RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(id)) throw const FormatException();
  final base = sourceUrl(_required(map['baseUrl'], 1024));
  final version = map['version'] ?? 1;
  final chapters = map['chapters'];
  if (version is! int ||
      version < 1 ||
      chapters is! Json ||
      (map['browse'] == null && map['search'] == null)) {
    throw const FormatException();
  }
  CatalogRules? catalog(Object? rule, {bool search = false}) {
    if (rule == null) return null;
    if (rule is! Json) throw const FormatException();
    final url = _required(rule['url'], 1024);
    if (search != url.contains('{query}')) throw const FormatException();
    final catalog = CatalogRules(
      url,
      _css(rule['items']),
      _css(rule['title']),
      _css(rule['link']),
      _optionalCss(rule['author']),
    );
    sourceUrl(catalog.request('q', 1), base: base, origin: base);
    return catalog;
  }

  return Source(
    id: id,
    name: _required(map['name'], 100),
    base: base,
    language: _optional(map['language']) ?? 'und',
    version: version,
    browse: catalog(map['browse']),
    search: catalog(map['search'], search: true),
    summary: _optionalCss(map['summary']),
    toc: _optionalCss(map['toc']),
    chapters: ChapterRules(
      _css(chapters['items']),
      _css(chapters['title']),
      _css(chapters['link']),
      chapters['reverse'] == true,
    ),
    content: _css(map['content']),
  );
}

Json _catalog(CatalogRules c) => {
  'url': c.url,
  'items': c.items,
  'title': c.title,
  'link': c.link,
  if (c.author != null) 'author': c.author,
};

String encodeSources(Iterable<Source> sources) => jsonEncode([
  for (final s in sources)
    if (s.edition case final entry?)
      {
        'id': entry.id,
        'pkg': entry.packageName,
        'lang': entry.language,
        'apk': entry.files.first.pathSegments.last,
        'code': entry.code,
        'version': entry.version,
        'nsfw': entry.adult,
        'description': '',
        'name': entry.name,
      }
    else
      {
        'id': s.id,
        'name': s.name,
        'version': s.version,
        'language': s.language,
        'baseUrl': s.base.toString(),
        if (s.browse case final rule?) 'browse': _catalog(rule),
        if (s.search case final rule?) 'search': _catalog(rule),
        if (s.summary != null) 'summary': s.summary,
        if (s.toc != null) 'toc': s.toc,
        'chapters': {
          'items': s.chapters.items,
          'title': s.chapters.title,
          'link': s.chapters.link,
          'reverse': s.chapters.reverse,
        },
        'content': s.content,
      },
]);

Json _legado(Json map) {
  final base = sourceUrl(_required(map['bookSourceUrl']));
  final search = map['ruleSearch'];
  final toc = map['ruleToc'];
  final content = map['ruleContent'];
  if (search is! Json || toc is! Json || content is! Json) {
    throw const FormatException();
  }
  String rule(Object? value) =>
      _required(value)
          .replaceFirst(RegExp(r'^@css:'), '')
          .replaceFirst(RegExp(r'@(href|text|textNodes)$'), '');
  final url = _required(
    map['searchUrl'],
    1024,
  ).replaceAll('{{key}}', '{query}').replaceAll('{{page}}', '{page}');
  if (url.contains(',{') || url.contains('{{') || url.contains('<js>')) {
    throw const FormatException();
  }
  final info = map['ruleBookInfo'];
  return {
    'id': 'legado.${base.host}',
    'name': map['bookSourceName'],
    'baseUrl': base.toString(),
    'language': 'zh',
    'search': {
      'url': url,
      'items': rule(search['bookList']),
      'title': rule(search['name']),
      'link': rule(search['bookUrl']),
      if (search['author'] != null) 'author': rule(search['author']),
    },
    if (info is Json && info['intro'] != null) 'summary': rule(info['intro']),
    if (info is Json && info['tocUrl'] != null) 'toc': rule(info['tocUrl']),
    'chapters': {
      'items': rule(toc['chapterList']),
      'title': rule(toc['chapterName']),
      'link': rule(toc['chapterUrl']),
    },
    'content': rule(content['content']),
  };
}
