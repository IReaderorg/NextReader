import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../domain/author_sources.dart';
import '../domain/inspect_source.dart';
import '../domain/source.dart';

/// The same HTTPS site boundary as actual catalog requests applies to examples.
/// No scripts, inline event handlers, frames or remote subresources execute.
RuleSuggestions detectSelectors(Uri page, RuleSection section, String raw) {
  if (raw.length > inspectionBytes ||
      utf8.encode(raw).length > inspectionBytes) {
    throw const SourceFailure('Choose a page no larger than 1 MB.');
  }
  final doc = html.parse(raw);
  for (final e in doc.querySelectorAll(
    'script, style, iframe, noscript, nav, template',
  )) {
    e.remove();
  }
  if (doc.querySelectorAll('*').length > 12000) {
    throw const SourceFailure('Choose a simpler page to analyze.');
  }
  final detector = _Detector(page, doc);
  switch (section) {
    case RuleSection.search:
    case RuleSection.explore:
      detector.books(section == RuleSection.explore);
    case RuleSection.chapters:
    case RuleSection.details:
    case RuleSection.content:
    case RuleSection.basic:
      break;
  }
  return detector.found;
}

final class _Detector {
  _Detector(this.page, this.doc);
  final Uri page;
  final Document doc;
  final RuleSuggestions found = {};
  static const _authors = [
    'span.author',
    'a.author',
    'div.author',
    'span.author-content a',
    'div.author-content a',
    'div.mg_author a',
    'p.author',
    '[class*=author]',
  ];
  static const _titles = [
    'h3.title a',
    'h3 a',
    'h4.title a',
    'h4 a',
    'div.title a',
    'div.post-title a',
    'div.book-title a',
    'a.title',
    'a.book-name',
    'a.novel-name',
    'h2 a',
    'a',
  ];
  static const _books = [
    'div.search-result',
    'div.result-item',
    'div.book-item',
    'div.novel-item',
    'div.story-item',
    'div.manga-item',
    'ul.book-list li',
    'ul.novel-list li',
    'ul.search-list li',
    'div.c-tabs-item__content',
    'article.post',
    'div.post',
    'div.entry',
    'div[class*=book]',
    'div[class*=novel]',
    'div[class*=item]',
    'li[class*=book]',
    'li[class*=novel]',
  ];
  static final _name = RegExp(r'^[A-Za-z][A-Za-z0-9_-]{0,40}$');

  String? _link(Element? e, [String attr = 'href']) {
    final raw = e?.attributes[attr]?.trim();
    if (raw == null || raw.isEmpty || raw.startsWith('#')) return null;
    try {
      final uri = sourceUrl(raw, base: page, origin: page);
      return uri == page ? null : raw;
    } on FormatException {
      return null;
    }
  }

  void _add(RuleInput field, String rule, String sample, [int count = 1]) {
    final text = sample.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) return;
    found[field] = (
      value: rule,
      count: count,
      sample: String.fromCharCodes(text.runes.take(120)),
    );
  }

  Iterable<String> _repeated() sync* {
    var remaining = 12;
    for (final parent in doc.querySelectorAll(
      'main, section, div, ul, ol, dl',
    )) {
      final children = parent.children;
      if (children.length < 3) continue;
      final tag = children.first.localName;
      if (tag == null ||
          !_name.hasMatch(tag) ||
          children.where((child) => child.localName == tag).length <
              children.length * 0.7)
        continue;
      final id = parent.id;
      final name = parent.classes.where(_name.hasMatch).firstOrNull;
      final root = _name.hasMatch(id)
          ? '#$id'
          : name != null
          ? '.$name'
          : parent.localName;
      if (root == null || root == 'div') continue;
      yield '$root > $tag';
      if (--remaining == 0) return;
    }
  }

  void books(bool explore) {
    for (final container in [..._books, ..._repeated()]) {
      final rows = doc.querySelectorAll(container);
      if (rows.length < 2) continue;
      final selected = rows.take(6);
      for (final title in _titles) {
        final valid = <String, Element>{};
        for (final row in selected) {
          final element = row.querySelector(title);
          final link = _link(element);
          if (link != null && element != null && element.text.trim().isNotEmpty)
            valid[link] = row;
        }
        if (valid.length < 2) continue;
        final item = valid.values.first;
        final name = item.querySelector(title)!.text;
        _add(
          explore ? RuleInput.exploreList : RuleInput.searchList,
          container,
          name,
          rows.length,
        );
        _add(
          explore ? RuleInput.exploreTitle : RuleInput.searchTitle,
          title,
          name,
          valid.length,
        );
        _add(
          explore ? RuleInput.exploreLink : RuleInput.searchLink,
          '$title@href',
          valid.keys.first,
          valid.length,
        );
        for (final author in _authors) {
          final text = item.querySelector(author)?.text.trim();
          if (text != null && text.isNotEmpty) {
            _add(
              explore ? RuleInput.exploreAuthor : RuleInput.searchAuthor,
              author,
              text,
            );
            break;
          }
        }
        for (final attr in [
          'data-src',
          'data-lazy-src',
          'data-original',
          'src',
        ]) {
          final src = _link(item.querySelector('img'), attr);
          if (src != null) {
            _add(
              explore ? RuleInput.exploreCover : RuleInput.searchCover,
              'img@$attr',
              src,
            );
            break;
          }
        }
        return;
      }
    }
  }
}
