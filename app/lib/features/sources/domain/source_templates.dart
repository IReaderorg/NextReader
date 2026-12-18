import 'author_sources.dart';

/// Starter selectors from IReader SourceTemplates. Applying a template is a
/// local edit only, preserving the website and the current enabled status.
enum SourceTemplate {
  wordpress('WordPress Novel', {
    RuleInput.group: 'WordPress',
    RuleInput.language: 'en',
    RuleInput.searchUrl: '{{baseUrl}}/?s={{key}}&post_type=wp-manga',
    RuleInput.searchList: 'div.c-tabs-item__content',
    RuleInput.searchTitle: 'div.post-title h3 a',
    RuleInput.searchAuthor: 'div.mg_author a',
    RuleInput.searchLink: 'div.post-title h3 a@href',
    RuleInput.searchCover: 'div.tab-thumb img@src',
    RuleInput.title: 'div.post-title h1',
    RuleInput.author: 'div.author-content a',
    RuleInput.summary: 'div.description-summary div.summary__content p',
    RuleInput.cover: 'div.summary_image img@src',
    RuleInput.chapters: 'li.wp-manga-chapter',
    RuleInput.chapterTitle: 'a',
    RuleInput.chapterLink: 'a@href',
    RuleInput.content: 'div.text-left, div.reading-content',
    RuleInput.remove: 'div.ads, script, div.code-block',
  }),
  madara('Madara Theme', {
    RuleInput.group: 'Madara',
    RuleInput.language: 'en',
    RuleInput.searchUrl: '{{baseUrl}}/?s={{key}}&post_type=wp-manga',
    RuleInput.searchList: 'div.row.c-tabs-item__content',
    RuleInput.searchTitle: 'div.post-title h3 a, div.post-title h4 a',
    RuleInput.searchAuthor: 'div.mg_author a, span.author-content a',
    RuleInput.searchLink: 'div.post-title a@href',
    RuleInput.searchCover:
        'img.img-responsive@data-src||img.img-responsive@src',
    RuleInput.title: 'div.post-title h1',
    RuleInput.author: 'div.author-content a',
    RuleInput.summary: 'div.summary__content p',
    RuleInput.cover:
        'div.summary_image img@data-src||div.summary_image img@src',
    RuleInput.chapters: 'li.wp-manga-chapter',
    RuleInput.chapterTitle: 'a',
    RuleInput.chapterLink: 'a@href',
    RuleInput.content: 'div.reading-content div.text-left',
    RuleInput.remove: 'div.ads, script, div.code-block, div.adsbox',
  }, reverse: true),
  generic('Generic Site', {
    RuleInput.language: 'en',
    RuleInput.searchUrl: '{{baseUrl}}/search?q={{key}}&page={{page}}',
    RuleInput.searchList: 'div.search-result, ul.book-list li',
    RuleInput.searchTitle: 'h3.title, a.book-name',
    RuleInput.searchAuthor: 'span.author',
    RuleInput.searchLink: 'a@href',
    RuleInput.searchCover: 'img@src',
    RuleInput.title: 'h1',
    RuleInput.author: 'span.author',
    RuleInput.summary: 'div.description, div.synopsis',
    RuleInput.cover: 'img.cover@src',
    RuleInput.chapters: 'ul.chapter-list li, div.chapters a',
    RuleInput.chapterTitle: 'a',
    RuleInput.chapterLink: 'a@href',
    RuleInput.content: 'div.content, div.chapter-content, article',
  }),
  chinese('Chinese Novel Site', {
    RuleInput.group: '中文',
    RuleInput.language: 'zh',
    RuleInput.searchUrl: '{{baseUrl}}/search.php?searchkey={{key}}',
    RuleInput.searchList: 'div.result-list div.result-item, ul.list li',
    RuleInput.searchTitle: 'a.bookname, h3 a',
    RuleInput.searchAuthor: 'span.author, a.author',
    RuleInput.searchLink: 'a@href',
    RuleInput.searchCover: 'img@src||img@data-src',
    RuleInput.title: 'div.book-info h1, h1.title',
    RuleInput.author: 'span.author a, div.info span:contains(作者)',
    RuleInput.summary: 'div.intro, div.description',
    RuleInput.cover: 'div.book-cover img@src',
    RuleInput.chapters: 'div.chapter-list dd, ul.chapter-list li',
    RuleInput.chapterTitle: 'a',
    RuleInput.chapterLink: 'a@href',
    RuleInput.content: 'div#content, div.content',
    RuleInput.remove: 'div.ad, script, p:contains(本章未完)',
  }),
  korean('Korean Novel Site', {
    RuleInput.group: '한국어',
    RuleInput.language: 'ko',
    RuleInput.searchUrl: '{{baseUrl}}/search?keyword={{key}}',
    RuleInput.searchList: 'div.novel-list div.novel-item',
    RuleInput.searchTitle: 'h3.title a',
    RuleInput.searchAuthor: 'span.author',
    RuleInput.searchLink: 'a@href',
    RuleInput.searchCover: 'img@src',
    RuleInput.title: 'h1.novel-title',
    RuleInput.author: 'span.author',
    RuleInput.summary: 'div.synopsis',
    RuleInput.cover: 'div.cover img@src',
    RuleInput.chapters: 'ul.chapter-list li',
    RuleInput.chapterTitle: 'a',
    RuleInput.chapterLink: 'a@href',
    RuleInput.content: 'div.chapter-content',
  });

  const SourceTemplate(this.title, this._values, {this.reverse = false});
  final String title;
  final Map<RuleInput, String> _values;
  final bool reverse;

  RuleDraft apply(RuleDraft before) {
    final next = RuleDraft(original: before.original)
      ..enabled = before.enabled
      ..reverse = reverse;
    for (final input in [
      RuleInput.sourceName,
      RuleInput.sourceUrl,
      RuleInput.comment,
    ]) {
      next[input] = before[input];
    }
    for (final entry in _values.entries) {
      next[entry.key] = entry.value;
    }
    return next;
  }
}
