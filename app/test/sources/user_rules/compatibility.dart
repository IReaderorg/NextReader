import 'dart:convert';

import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import '../registry.dart' show MemoryStore;

const example = {
  'bookSourceUrl': 'https://shelf.example.org',
  'bookSourceName': 'Shelf',
  'bookSourceGroup': 'Stories',
  'bookSourceComment': 'Personal rules',
  'lang': 'fa',
  'enabled': false,
  'bookSourceType': 0,
  'searchUrl': '/find?q={{key}}&n={{page}}',
  'exploreUrl': '/latest?n={{page}}',
  'ruleExplore': {
    'bookList': '.entry',
    'name': 'h2@text',
    'bookUrl': 'a@href',
    'coverUrl': 'img@data-src',
  },
  'ruleSearch': {
    'bookList': '@css:article',
    'name': '.name@text',
    'bookUrl': 'a@href',
    'author': '',
    'coverUrl': 'img@src',
  },
  'ruleBookInfo': {
    'name': 'h1@text',
    'author': '.byline',
    'intro': '',
    'tocUrl': '',
    'coverUrl': '#art@src',
  },
  'ruleToc': {
    'chapterList': 'li',
    'chapterName': 'a@text',
    'chapterUrl': 'a@href',
    'isReverse': true,
    'nextTocUrl': 'a.next@href',
  },
  'ruleContent': {
    'content': '#prose@text',
    'purify': '.ad',
    'nextContentUrl': '.more@href',
  },
};

void check(bool result, String why) {
  if (!result) throw StateError(why);
}

Future<void> main() async {
  Source read(Object value) => decodeSources(jsonEncode(value)).sources.single;
  final source = read(example);
  for (final current in [
    source,
    decodeSources(encodeSources([source])).sources.single,
  ]) {
    check(
      current.id == 'legado.shelf.example.org' && current.language == 'fa',
      'keep source identity and language',
    );
    check(
      current.search!.request('two words', 3) == '/find?q=two%20words&n=3' &&
          current.search!.author == null,
      'search and empty optional fields',
    );
    check(current.browse?.request('', 2) == '/latest?n=2', 'explore');
    check(
      current.details?.title == 'h1' && current.details?.author == '.byline',
      'detail selectors',
    );
    check(current.chapters.reverse, 'chapter order');
  }
  final registry = SourceRegistry(MemoryStore());
  await registry.install([source], null);
  check(!registry.entries.single.enabled, 'disabled imports stay disabled');
  await registry.enable(source.id, true);
  await registry.install([source], null);
  check(registry.entries.single.enabled, 'keep local choice when reinstalling');
  final onlyExplore = Map<String, Object?>.of(example)
    ..remove('searchUrl')
    ..remove('ruleSearch');
  check(
    read(onlyExplore).canBrowse && !read(onlyExplore).canSearch,
    'explore only',
  );
  for (final unsupported in [
    {...example, 'bookSourceType': 2},
    {...example, 'exploreUrl': '//unapproved.example.org/books'},
    {...example, 'searchUrl': '/a?q={{key}},{"method":"POST"}'},
    {
      ...example,
      'ruleContent': {'content': '<js>fake</js>'},
    },
  ]) {
    try {
      read(unsupported);
      throw StateError('accepted invalid rule');
    } on SourceFailure {
      continue;
    }
  }
}
