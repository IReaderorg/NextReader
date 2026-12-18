import 'package:nextreader/features/sources/data/selector_detector.dart';
import 'package:nextreader/features/sources/domain/author_sources.dart';
import 'package:nextreader/features/sources/domain/source.dart';

import 'compatibility.dart' show check;

const listing = """
<nav><a href="/wrong">Skip</a></nav><main>
<div class="book-item"><a href="/art"><img data-src="/cover.png"></a><h3><a href="/book">First</a></h3><span class="author">Ada</span></div>
<div class="book-item"><h3><a href="/two">Second</a></h3><span class="author">Bob</span></div>
</main>""";

void main() {
  final page = Uri.parse('https://shelf.example.org/find');
  final detected = detectSelectors(page, RuleSection.search, listing);
  check(detected[RuleInput.searchList]?.count == 2, 'repeat');
  check(detected[RuleInput.searchTitle]?.sample == 'First', 'title');
  check(
    detected[RuleInput.searchLink]?.sample == '/book',
    'link not thumbnail',
  );
  check(detected[RuleInput.searchAuthor]?.sample == 'Ada', 'author');
  check(detected[RuleInput.searchCover]?.value == 'img@data-src', 'cover');
  check(
    detected.keys.every((key) => key.section == RuleSection.search),
    'scope',
  );
  final explore = detectSelectors(page, RuleSection.explore, listing);
  check(explore[RuleInput.exploreLink]?.value == 'h3 a@href', 'explore');
  final alternate = detectSelectors(
    page,
    RuleSection.search,
    '<main id="entries">${List.generate(3, (i) => '<section><h4><a href="/b$i">Title $i</a></h4></section>').join()}</main>',
  );
  check(alternate[RuleInput.searchList]?.count == 3, 'repeated custom tags');
  check(
    detectSelectors(
      page,
      RuleSection.search,
      listing.replaceAll('href="/', 'href="https://other.example.org/'),
    ).isEmpty,
    'reject cross-site results',
  );
  check(
    detectSelectors(
      page,
      RuleSection.chapters,
      '<ul><li><a href="/home">Home</a></li></ul>',
    ).isEmpty,
    'not a chapter list',
  );
  try {
    detectSelectors(page, RuleSection.search, 'x' * (1024 * 1024 + 1));
    throw StateError('unbounded HTML');
  } on SourceFailure {
    return;
  }
}
