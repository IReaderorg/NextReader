import 'dart:convert';

import '../domain/author_sources.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/user_source.dart';
import 'source_codec.dart';

/// Keep IReader field names in one round-trip mapping. The same decoder that
/// reviews public files validates every edit before a source is installed.
final class RuleDocuments implements RuleDocumentCodec {
  const RuleDocuments();

  static String _path(RuleInput field) => switch (field) {
    RuleInput.sourceName => 'bookSourceName',
    RuleInput.sourceUrl => 'bookSourceUrl',
    RuleInput.group => 'bookSourceGroup',
    RuleInput.language => 'lang',
    RuleInput.comment => 'bookSourceComment',
    RuleInput.searchUrl => 'searchUrl',
    RuleInput.exploreUrl => 'exploreUrl',
    RuleInput.searchList => 'ruleSearch.bookList',
    RuleInput.searchTitle => 'ruleSearch.name',
    RuleInput.searchAuthor => 'ruleSearch.author',
    RuleInput.searchLink => 'ruleSearch.bookUrl',
    RuleInput.searchCover => 'ruleSearch.coverUrl',
    RuleInput.title => 'ruleBookInfo.name',
    RuleInput.author => 'ruleBookInfo.author',
    RuleInput.summary => 'ruleBookInfo.intro',
    RuleInput.cover => 'ruleBookInfo.coverUrl',
    RuleInput.directory => 'ruleBookInfo.tocUrl',
    RuleInput.chapters => 'ruleToc.chapterList',
    RuleInput.chapterTitle => 'ruleToc.chapterName',
    RuleInput.chapterLink => 'ruleToc.chapterUrl',
    RuleInput.nextDirectory => 'ruleToc.nextTocUrl',
    RuleInput.content => 'ruleContent.content',
    RuleInput.nextContent => 'ruleContent.nextContentUrl',
    RuleInput.remove => 'ruleContent.purify',
    RuleInput.exploreList => 'ruleExplore.bookList',
    RuleInput.exploreTitle => 'ruleExplore.name',
    RuleInput.exploreAuthor => 'ruleExplore.author',
    RuleInput.exploreLink => 'ruleExplore.bookUrl',
    RuleInput.exploreCover => 'ruleExplore.coverUrl',
  };

  Json _section(Json root, List<String> path) {
    if (path.length == 1) return root;
    return (root[path.first] ??= <String, Object?>{}) as Json;
  }

  @override
  RuleDraft draft(UserSource source, {InstalledSource? original}) {
    final value = jsonDecode(
      encodeUserRule(source, enabled: source.initiallyEnabled),
    ) as Json;
    final result = RuleDraft(original: original)
      ..reverse = source.chapters.reverse
      ..enabled = source.initiallyEnabled;
    for (final field in RuleInput.values) {
      final path = _path(field).split('.');
      result[field] = _section(value, path)[path.last] as String? ?? '';
    }
    return result;
  }

  @override
  UserSource parse(String document) {
    final result = decodeSources(document.trim());
    if (result.rejected != 0 ||
        result.extensions.isNotEmpty ||
        result.sources.length != 1 ||
        result.sources.single is! UserSource) {
      throw const SourceFailure('Open one editable user source at a time.');
    }
    return result.sources.single as UserSource;
  }

  @override
  UserSource compile(RuleDraft draft) {
    final rule = <String, Object?>{
      'enabled': draft.enabled,
      'ruleToc': <String, Object?>{'isReverse': draft.reverse},
    };
    for (final field in RuleInput.values) {
      if (!draft.has(field)) continue;
      final path = _path(field).split('.');
      _section(rule, path)[path.last] = draft[field].trim();
    }
    return compileUserRule(rule, original: draft.original?.source);
  }

  @override
  String render(UserSource source, bool enabled, {bool link = false}) => link
      ? userSourceLink(source, enabled: enabled)
      : encodeUserRule(source, enabled: enabled);

  @override
  String bundle(List<InstalledSource> entries) {
    final raw = jsonEncode([
      for (final entry in entries)
        if (entry.editable)
          jsonDecode(render(entry.source as UserSource, entry.enabled)),
    ]);
    if (utf8.encode(raw).length > maxManifestBytes) {
      throw const SourceFailure(
        'Export smaller groups of sources to fit the 1 MB limit.',
      );
    }
    return raw;
  }
}
