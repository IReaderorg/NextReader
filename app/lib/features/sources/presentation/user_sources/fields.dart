part of 'list.dart';

extension _Sections on RuleSection {
  String label(AppStrings l) => switch (this) {
    RuleSection.basic => 'Basic',
    RuleSection.search => l.search,
    RuleSection.details => l.bookInfo,
    RuleSection.chapters => l.chapters,
    RuleSection.content => l.content,
    RuleSection.explore => 'Explore',
  };

  String hint(AppStrings l) => switch (this) {
    RuleSection.basic => l.sourceTemplateHint,
    RuleSection.search => l.searchSelectorHint,
    RuleSection.details => l.detailsSelectorHint,
    RuleSection.chapters => l.tocSelectorHint,
    RuleSection.content => l.chapterSelectorHint,
    RuleSection.explore => l.exploreSelectorHint,
  };
}

extension _Input on RuleInput {
  (String, String) describe(AppStrings l) => switch (this) {
    RuleInput.sourceName => (l.sourceName, 'My Novel Source'),
    RuleInput.sourceUrl => (l.sourceUrl, 'https://example.org'),
    RuleInput.group => (l.group, 'English'),
    RuleInput.language => (l.languageCode, 'en'),
    RuleInput.comment => (l.sourceComment, ''),
    RuleInput.searchUrl => (l.searchUrl, '/search?q={{key}}&page={{page}}'),
    RuleInput.exploreUrl => (l.exploreUrl, '/latest?page={{page}}'),
    RuleInput.searchList ||
    RuleInput.exploreList => (l.bookListSelector, 'article'),
    RuleInput.searchTitle ||
    RuleInput.exploreTitle => (l.bookNameSelector, 'h2 a'),
    RuleInput.searchLink ||
    RuleInput.exploreLink => (l.bookUrlSelector, 'a@href'),
    RuleInput.author ||
    RuleInput.searchAuthor ||
    RuleInput.exploreAuthor => (l.authorSelector, '.author'),
    RuleInput.searchCover ||
    RuleInput.exploreCover ||
    RuleInput.cover => (l.coverUrlSelector, 'img@src'),
    RuleInput.title => (l.detailNameSelector, 'h1'),
    RuleInput.summary => (l.descriptionSelector, '.synopsis'),
    RuleInput.directory => (l.tocUrlSelector, 'a.chapters@href'),
    RuleInput.chapters => (l.chapterListSelector, 'li.chapter'),
    RuleInput.chapterTitle => (l.chapterNameSelector, 'a@text'),
    RuleInput.chapterLink => (l.chapterUrlSelector, 'a@href'),
    RuleInput.nextDirectory ||
    RuleInput.nextContent => (l.nextPageSelector, 'a.next@href'),
    RuleInput.content => (l.contentSelector, '#prose'),
    RuleInput.remove => (l.removeSelectors, '.ad'),
  };
}

class _FormPage extends StatelessWidget {
  const _FormPage({
    required this.draft,
    required this.section,
    required this.validate,
    required this.refresh,
    required this.chooseTemplate,
  });
  final RuleDraft draft;
  final RuleSection section;
  final bool validate;
  final VoidCallback refresh;
  final VoidCallback chooseTemplate;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SingleChildScrollView(
      key: PageStorageKey(section),
      padding: Space.sheet,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (section == RuleSection.basic)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const Key('source-template'),
                onPressed: chooseTemplate,
                icon: const Icon(Icons.copy_all_outlined),
                label: Text(l.chooseTemplate),
              ),
            ),
          Text(section.hint(l), style: Theme.of(context).textTheme.bodyMedium),
          for (final field in RuleInput.values.where(
            (input) => input.section == section,
          )) ...[const SizedBox(height: Space.lg), _field(context, field)],
          if (section == RuleSection.basic)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(l.enabled),
              value: draft.enabled,
              onChanged: (value) {
                draft.enabled = value;
                refresh();
              },
            ),
          if (section == RuleSection.chapters)
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: Text(l.reverseChapterOrder),
              value: draft.reverse,
              onChanged: (value) {
                draft.reverse = value;
                refresh();
              },
            ),
        ],
      ),
    );
  }

  Widget _field(BuildContext context, RuleInput field) {
    final (label, hint) = field.describe(context.l10n);
    final plain = const {
      RuleInput.sourceName,
      RuleInput.comment,
      RuleInput.group,
    }.contains(field);
    return TextFormField(
      key: Key('source-input-${field.name}'),
      initialValue: draft[field],
      autocorrect: false,
      enableSuggestions: false,
      maxLines: field == RuleInput.comment ? 2 : 1,
      textDirection: plain ? null : TextDirection.ltr,
      onChanged: (input) {
        draft[field] = input;
        if (validate) refresh();
      },
      decoration: InputDecoration(
        border: const OutlineInputBorder(),
        labelText: label,
        hintText: hint,
        errorText: validate && draft.missing.contains(field)
            ? 'Required'
            : null,
      ),
    );
  }
}
