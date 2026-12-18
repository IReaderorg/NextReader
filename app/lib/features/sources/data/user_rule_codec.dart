part of 'source_codec.dart';

bool _filled(Object? field) =>
    field != null && (field is! String || field.trim().isNotEmpty);

String _selector(Object? value) =>
    _required(value)
        .replaceFirst(RegExp(r'^@css:'), '')
        .replaceFirst(RegExp(r'@(href|text|textNodes)$'), '');

String? _imageField(Object? raw) {
  if (!_filled(raw)) return null;
  final choices = _required(raw).split('||');
  if (choices.length > 4) throw const FormatException();
  return choices.map(_imageSelector).join('||');
}

String _imageSelector(String raw) {
  final pair = _required(raw).replaceFirst(RegExp(r'^@css:'), '').split('@');
  final selector = _css(pair.first);
  final attr = pair.length == 1 ? 'src' : pair.last;
  if (pair.length > 2 ||
      !const {
        'src',
        'data-src',
        'data-lazy-src',
        'data-original',
        'content',
      }.contains(attr)) {
    throw const FormatException();
  }
  return '$selector@$attr';
}

Json _userList(Uri base, String template, Object? value) {
  if (value is! Json) throw const FormatException();
  final url = template
      .replaceAll(
        '{{baseUrl}}',
        base.toString().replaceFirst(RegExp(r'/+$'), ''),
      )
      .replaceAll('{{key}}', '{query}')
      .replaceAll('{{page}}', '{page}');
  if (url.contains(',{') ||
      url.contains('{{') ||
      url.toLowerCase().contains('<js>')) {
    throw const FormatException();
  }
  return {
    'url': url,
    'items': _selector(value['bookList']),
    'title': _selector(value['name']),
    'link': _selector(value['bookUrl']),
    if (_filled(value['author'])) 'author': _selector(value['author']),
  };
}

UserSource compileUserRule(Json fields, {Source? original}) {
  try {
    final map = _legado(fields);
    if (original != null) {
      map['id'] = original.id;
      map['version'] = original.version;
    }
    return _parse(map) as UserSource;
  } on FormatException {
    throw const SourceFailure(
      'Check the website, URL templates, and CSS selectors. All requests must use the same HTTPS website.',
    );
  }
}

Json _legado(Json map) {
  if ((map['bookSourceType'] ?? 0) != 0) throw const FormatException();
  final base = sourceUrl(_required(map['bookSourceUrl'], 1024));
  final toc = map['ruleToc'];
  final content = map['ruleContent'];
  final info = map['ruleBookInfo'];
  final search = map['ruleSearch'];
  final explore = map['ruleExplore'];
  if (toc is! Json || content is! Json) throw const FormatException();
  return {
    'id': 'legado.${base.host}',
    'name': map['bookSourceName'],
    'baseUrl': base.toString(),
    'language': _filled(map['lang']) ? map['lang'] : 'en',
    'enabled': map['enabled'] ?? true,
    if (_filled(map['bookSourceGroup'])) 'group': map['bookSourceGroup'],
    if (_filled(map['bookSourceComment'])) 'comment': map['bookSourceComment'],
    if (_filled(map['searchUrl']))
      'search': _userList(
        base,
        _required(map['searchUrl'], 1024),
        map['ruleSearch'],
      ),
    if (_filled(map['exploreUrl']))
      'browse': _userList(
        base,
        _required(map['exploreUrl'], 1024),
        map['ruleExplore'],
      ),
    if (search is Json) 'searchCover': search['coverUrl'],
    if (explore is Json) 'exploreCover': explore['coverUrl'],
    if (_filled(toc['nextTocUrl'])) 'nextToc': _selector(toc['nextTocUrl']),
    if (_filled(content['nextContentUrl']))
      'nextContent': _selector(content['nextContentUrl']),
    if (_filled(content['purify'])) 'purify': _selector(content['purify']),
    if (info is Json) ...{
      'detailCover': info['coverUrl'],
      if (_filled(info['name'])) 'detailTitle': _selector(info['name']),
      if (_filled(info['author'])) 'detailAuthor': _selector(info['author']),
      if (_filled(info['intro'])) 'summary': _selector(info['intro']),
      if (_filled(info['tocUrl'])) 'toc': _selector(info['tocUrl']),
    },
    'chapters': {
      'items': _selector(toc['chapterList']),
      'title': _selector(toc['chapterName']),
      'link': _selector(toc['chapterUrl']),
      'reverse': toc['isReverse'] == true,
    },
    'content': _selector(content['content']),
  };
}
