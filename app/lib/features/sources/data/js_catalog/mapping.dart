import 'dart:convert';

import '../../domain/source.dart';
import '../html_catalog.dart' show sourceHtmlText;

typedef CatalogPayload = ({
  Source source,
  Map<String, Object?> output,
  RemoteBook? book,
});

typedef CatalogResult<T> = ({T value, Map<Uri, Uri> covers});

void _remember(Map<Uri, Uri> covers, Source source, Uri book, Object? raw) {
  if (raw is! String || covers.containsKey(book)) return;
  try {
    covers[book] = sourceCover(source, raw);
  } on FormatException {
    // Optional artwork must never prevent reading valid text.
  }
}

enum KeyKind { book, chapter }

const _badKey = SourceFailure(
  'This link does not belong to the selected extension.',
);
const _badData = SourceFailure('The extension returned invalid catalog data.');

String _token(String raw) =>
    base64Url.encode(utf8.encode(raw)).replaceAll('=', '');

/// Durable HTTPS-shaped identities for the linked library. These values
/// are decoded only for the original module and never sent to a web server.
Uri _identity(Source source, KeyKind kind, Object? path) {
  final module = source.edition?.packageName;
  if (module == null ||
      path is! String ||
      path.trim().isEmpty ||
      path.contains('\x00')) {
    throw _badKey;
  }
  final bundle = source.edition?.format == ExtensionFormat.ireaderJs;
  final url = Uri.parse(source.base.origin).replace(
    pathSegments: [
      '.nextreader',
      bundle ? 'irjs1' : 'ln1',
      _token(bundle ? '${source.id}:$module' : module),
      kind.name,
      _token(path),
    ],
  );
  if (url.toString().length > 4096) {
    throw const SourceFailure(
      'This extension returned a link too long to save.',
    );
  }
  return url;
}

String sourceKey(Source source, Uri url, KeyKind kind) {
  if (url.toString().length > 4096 ||
      url.scheme != 'https' ||
      url.userInfo.isNotEmpty ||
      url.origin != source.base.origin ||
      url.hasQuery ||
      url.hasFragment ||
      url.pathSegments.length != 5) {
    throw _badKey;
  }
  try {
    final encoded = url.pathSegments.last;
    final path = utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
    if (_identity(source, kind, path).toString() != url.toString()) {
      throw _badKey;
    }
    return path;
  } on FormatException {
    throw _badKey;
  }
}

String _label(Object? raw, {bool optional = false}) {
  if (raw == null && optional) return '';
  if (raw is! String || raw.length > 4096 || utf8.encode(raw).length > 4096) {
    throw _badData;
  }
  final result = raw.replaceAll(_unsafe, ' ').replaceAll(_space, ' ').trim();
  if (result.isEmpty && !optional) throw _badData;
  return result;
}

final _unsafe = RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]');
final _space = RegExp(r'\s+');

CatalogResult<List<RemoteBook>> decodeBooks(CatalogPayload payload) {
  final covers = <Uri, Uri>{};
  final records = payload.output['Books']! as List<Object?>;
  final books = <Uri, RemoteBook>{};
  for (final record in records) {
    final item = record! as Map<String, Object?>;
    final url = _identity(payload.source, KeyKind.book, item['path']);
    final title = _label(item['name']);
    _remember(covers, payload.source, url, item['cover']);
    books.putIfAbsent(url, () => (url: url, title: title, author: ''));
  }
  return (value: books.values.toList(growable: false), covers: covers);
}

CatalogResult<BookDetails> decodeDetails(CatalogPayload payload) {
  final novel = payload.output['Novel']! as Map<String, Object?>;
  final book = payload.book!;
  final title = _label(novel['name']);
  final author = _label(novel['author'], optional: true);
  final raw = novel['summary'];
  if (raw != null && raw is! String) throw _badData;
  final summary = raw is String && raw.isNotEmpty ? sourceHtmlText(raw) : '';
  final chapters = <Uri, RemoteChapter>{};
  for (final record in novel['chapters']! as List<Object?>) {
    final item = record! as Map<String, Object?>;
    final url = _identity(payload.source, KeyKind.chapter, item['path']);
    final title = _label(item['name']);
    chapters.putIfAbsent(url, () => (url: url, title: title));
  }
  if (chapters.isEmpty) {
    throw const SourceFailure('No readable chapters found.');
  }
  final covers = <Uri, Uri>{};
  _remember(covers, payload.source, book.url, novel['cover']);
  return (
    covers: covers,
    value: (
      book: (
        url: book.url,
        title: title,
        author: author.isEmpty ? book.author : author,
      ),
      summary: summary,
      chapters: chapters.values.toList(growable: false),
    ),
  );
}

CatalogResult<String> decodeChapter(CatalogPayload payload) {
  final text = sourceHtmlText(payload.output['Chapter']! as String);
  if (text.isEmpty) {
    throw const SourceFailure('No readable chapter text found.');
  }
  return (value: text, covers: const <Uri, Uri>{});
}
