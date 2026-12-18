part of 'source_codec.dart';

const _sharePrefix = 'ireader://source?data=';

String _readUserLink(String input) {
  if (!input.startsWith(_sharePrefix)) return input;
  final token = input.substring(_sharePrefix.length);
  if (!RegExp(r'^[a-zA-Z0-9+/_-]+={0,2}$').hasMatch(token)) {
    throw const FormatException();
  }
  final raw = base64.decode(base64.normalize(token));
  // Older Kotlin exporters wrote one or two zero bytes for a short tail.
  var end = raw.length;
  for (var i = 0; i < 2 && end > 0 && raw[end - 1] == 0; i++) {
    end--;
  }
  final json = utf8.decode(raw.sublist(0, end));
  final record = jsonDecode(json);
  if (record is! Json ||
      record['bookSourceUrl'] is! String ||
      _extension(record) != null) {
    throw const FormatException();
  }
  return json;
}

String _template(CatalogRules rule) =>
    rule.url.replaceAll('{query}', '{{key}}').replaceAll('{page}', '{{page}}');

Json _exportList(CatalogRules rule, String? image) => {
  'bookList': rule.items,
  'name': '${rule.title}@text',
  'bookUrl': '${rule.link}@href',
  if (rule.author != null) 'author': '${rule.author}@text',
  'coverUrl': ?image,
};

Json _userRule(UserSource source, bool enabled) => {
  'bookSourceName': source.name,
  'bookSourceUrl': source.base.toString(),
  'bookSourceType': 0,
  'lang': source.language,
  'enabled': enabled,
  if (source.group != null) 'bookSourceGroup': source.group,
  if (source.comment != null) 'bookSourceComment': source.comment,
  if (source.search case final search?) ...{
    'searchUrl': _template(search),
    'ruleSearch': _exportList(search, source.searchCover),
  },
  if (source.browse case final browse?) ...{
    'exploreUrl': _template(browse),
    'ruleExplore': _exportList(browse, source.exploreCover),
  },
  'ruleBookInfo': {
    if (source.details?.title.isNotEmpty == true)
      'name': '${source.details!.title}@text',
    if (source.details?.author != null)
      'author': '${source.details!.author}@text',
    if (source.summary != null) 'intro': '${source.summary}@text',
    if (source.toc != null) 'tocUrl': '${source.toc}@href',
    if (source.detailCover != null) 'coverUrl': source.detailCover,
  },
  'ruleToc': {
    'chapterList': source.chapters.items,
    'chapterName': '${source.chapters.title}@text',
    'chapterUrl': '${source.chapters.link}@href',
    'isReverse': source.chapters.reverse,
    if (source.nextToc != null) 'nextTocUrl': '${source.nextToc}@href',
  },
  'ruleContent': {
    'content': '${source.content}@text',
    if (source.purify != null) 'purify': source.purify,
    if (source.nextContent != null)
      'nextContentUrl': '${source.nextContent}@href',
  },
};

String encodeUserRule(UserSource source, {required bool enabled}) =>
    const JsonEncoder.withIndent('  ').convert(_userRule(source, enabled));

String userSourceLink(UserSource source, {required bool enabled}) =>
    _sharePrefix +
    base64Encode(utf8.encode(jsonEncode(_userRule(source, enabled))));
