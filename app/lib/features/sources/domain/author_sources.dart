import 'registry.dart';
import 'source.dart';
import 'user_source.dart';

enum RuleSection { basic, search, details, chapters, content, explore }

enum RuleInput {
  sourceName(RuleSection.basic),
  sourceUrl(RuleSection.basic),
  group(RuleSection.basic),
  language(RuleSection.basic),
  comment(RuleSection.basic),
  searchUrl(RuleSection.basic),
  exploreUrl(RuleSection.basic),
  searchList(RuleSection.search),
  searchTitle(RuleSection.search),
  searchAuthor(RuleSection.search),
  searchLink(RuleSection.search),
  searchCover(RuleSection.search),
  title(RuleSection.details),
  author(RuleSection.details),
  summary(RuleSection.details),
  cover(RuleSection.details),
  directory(RuleSection.details),
  chapters(RuleSection.chapters),
  chapterTitle(RuleSection.chapters),
  chapterLink(RuleSection.chapters),
  nextDirectory(RuleSection.chapters),
  content(RuleSection.content),
  nextContent(RuleSection.content),
  remove(RuleSection.content),
  exploreList(RuleSection.explore),
  exploreTitle(RuleSection.explore),
  exploreAuthor(RuleSection.explore),
  exploreLink(RuleSection.explore),
  exploreCover(RuleSection.explore);

  const RuleInput(this.section);
  final RuleSection section;
}

/// A partial draft never represents an installation. Saving first compiles the
/// complete set, then compares the entry that was opened with the current one.
final class RuleDraft {
  RuleDraft({this.original});
  final InstalledSource? original;
  final _fields = <RuleInput, String>{RuleInput.language: 'en'};
  bool enabled = true;
  bool reverse = false;
  String operator [](RuleInput field) => _fields[field] ?? '';
  void operator []=(RuleInput field, String value) => _fields[field] = value;
  bool has(RuleInput field) => this[field].trim().isNotEmpty;
  bool wouldReplace(RuleDraft next) {
    final defaults = RuleDraft();
    return reverse && !next.reverse ||
        RuleInput.values.any(
          (field) =>
              has(field) &&
              this[field] != next[field] &&
              this[field] != defaults[field],
        );
  }

  List<RuleInput> get missing => [
    RuleInput.sourceName,
    RuleInput.sourceUrl,
    if (!has(RuleInput.exploreUrl)) RuleInput.searchUrl,
    if (has(RuleInput.searchUrl)) ...[
      RuleInput.searchList,
      RuleInput.searchTitle,
      RuleInput.searchLink,
    ],
    RuleInput.chapters,
    RuleInput.chapterTitle,
    RuleInput.chapterLink,
    RuleInput.content,
    if (has(RuleInput.exploreUrl)) ...[
      RuleInput.exploreList,
      RuleInput.exploreTitle,
      RuleInput.exploreLink,
    ],
  ].where((input) => !has(input)).toList(growable: false);
}

abstract interface class RuleDocumentCodec {
  RuleDraft draft(UserSource source, {InstalledSource? original});
  UserSource parse(String document);
  UserSource compile(RuleDraft draft);
  String render(UserSource source, bool enabled, {bool link = false});
  String bundle(List<InstalledSource> entries);
}

final class AuthorSources {
  const AuthorSources(this.registry, this._codec);
  final SourceRegistry registry;
  final RuleDocumentCodec _codec;

  RuleDraft open([InstalledSource? entry]) {
    if (entry == null) return RuleDraft();
    if (!entry.editable) {
      throw const SourceFailure('Choose a local source to edit.');
    }
    return _codec.draft(entry.source as UserSource, original: entry)
      ..enabled = entry.enabled;
  }

  RuleDraft import(String document, {InstalledSource? replacing}) =>
      _codec.draft(_codec.parse(document), original: replacing);

  UserSource check(RuleDraft draft) {
    if (draft.missing.isNotEmpty) {
      throw const SourceFailure(
        'Complete the required fields and add a search or explore URL.',
      );
    }
    if (draft.has(RuleInput.searchUrl) &&
        !draft[RuleInput.searchUrl].contains('{{key}}')) {
      throw const SourceFailure('Include {{key}} in the search URL.');
    }
    return _codec.compile(draft);
  }

  Future<void> save(RuleDraft draft) async {
    final source = check(draft);
    await registry.saveUserSource(source, replacing: draft.original);
  }

  String export(RuleDraft draft, {bool link = false}) =>
      _codec.render(check(draft), draft.enabled, link: link);

  String exportAll() => _codec.bundle(registry.userSources);
}
