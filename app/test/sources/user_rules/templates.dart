import 'dart:convert';

import 'package:nextreader/features/sources/data/html_catalog.dart';
import 'package:nextreader/features/sources/data/rule_documents.dart';
import 'package:nextreader/features/sources/data/source_codec.dart';
import 'package:nextreader/features/sources/domain/author_sources.dart';
import 'package:nextreader/features/sources/domain/source.dart';
import 'package:nextreader/features/sources/domain/source_templates.dart';

import 'compatibility.dart' show check, example;

Future<void> main() async {
  const codec = RuleDocuments();
  final draft = RuleDraft()
    ..[RuleInput.sourceName] = 'Travel'
    ..[RuleInput.sourceUrl] = 'https://shelf.example.org/';
  check(SourceTemplate.values.length == 5, 'IReader templates');
  for (final template in SourceTemplate.values) {
    final snapshot = template.apply(draft);
    check(
      snapshot.missing.isEmpty && snapshot[RuleInput.sourceName] == 'Travel',
      'keep website',
    );
    final ready = codec.compile(snapshot);
    final loaded = codec.parse(codec.render(ready, true));
    check(
      loaded.search!.request('fire', 1).contains('fire') &&
          !loaded.search!.request('fire', 1).contains('{{'),
      'apply placeholders',
    );
  }
  check(!draft.has(RuleInput.searchList), 'no mutation before apply');
  final first = SourceTemplate.madara.apply(draft);
  check(!draft.wouldReplace(first), 'new draft');
  check(
    first.wouldReplace(SourceTemplate.generic.apply(first)),
    'protect previous edits',
  );
  check(!first.wouldReplace(SourceTemplate.madara.apply(first)), 'same rules');
  final seen = <String>[];
  final images = <String>[];
  final catalog = HtmlCatalog(
    load: (uri, {source}) async {
      seen.add(uri.toString());
      return uri.path == '/one'
          ? '<div id="content">Story<p>本章未完</p><div class="ad">No</div></div>'
          : '<div class="result-list"><div class="result-item"><a href="/book" class="bookname">T</a><img data-src="/art"></div></div>';
    },
    onCover: (_, _, uri) => images.add(uri.path),
  );
  final chinese = codec.compile(SourceTemplate.chinese.apply(draft));
  final result = await catalog.browse(chinese, 'two books', 1);
  check(
    result.single.title == 'T' && images.single == '/art',
    'CSS alternatives and fallback attributes',
  );
  check(
    seen.single == 'https://shelf.example.org/search.php?searchkey=two%20books',
    'one website origin',
  );
  check(
    await catalog.read(chinese, (
          title: 'A',
          url: chinese.base.resolve('/one'),
        )) ==
        'Story',
    'purify',
  );
  for (final invalid in [
    'a,,b',
    'a,b,c,d,e,f,g,h,i',
    'a:hover',
    'a, <script>',
    'a||b',
  ]) {
    try {
      decodeSources(
        jsonEncode({
          ...example,
          'ruleContent': {'content': invalid},
        }),
      );
      throw StateError('allowed $invalid');
    } on SourceFailure {
      continue;
    }
  }
}
