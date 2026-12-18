import 'package:nextreader/features/reader/presentation/word_emphasis.dart';

void _expect(bool value, String reason) {
  if (!value) throw StateError(reason);
}

void checkEmphasis() {
  const text = 'Ocean  river\nWave\t👨‍👩‍👧‍👦ab  e\u0301x.';
  final runs = wordEmphasis(text);
  final words = [for (final run in runs) text.substring(run.start, run.end)];
  _expect(
    words.join('|') == 'Oce|an|riv|er|Wav|e|👨‍👩‍👧‍👦a|b|e\u0301x|.',
    words.join('|'),
  );
  _expect(runs.first.strong && !runs[1].strong, 'Lost emphasis weights');
  final clipped = wordEmphasis(text, start: 2, end: 9);
  _expect(
    clipped.map((r) => text.substring(2 + r.start, 2 + r.end)).join('|') ==
        'e|an|ri',
    'Layout clipped the wrong word boundary',
  );
  _expect(
    wordEmphasis('a b c').every((run) => run.strong),
    'Short words should be emphasized.',
  );
  _expect(wordEmphasis('x' * 3000).isEmpty, 'Bound an uninterrupted token');
  _expect(
    wordEmphasis('a ' * 120000).isEmpty,
    'Do not allocate per-word spans on huge text in one frame.',
  );
  final section = wordEmphasis('word ' * 80000, start: 200001, end: 200012);
  _expect(
    section.first.start == 0 && section.first.end == 2 && section.first.strong,
    'Visible window ignored the source word.',
  );
  for (final chunk in [
    'مرحباً',
    '中文',
    'हिन्दी',
    '🇮🇷سلام',
    '\r\n',
    ' 👨🏻‍🤝‍👨🏽 ',
  ]) {
    var last = 0;
    for (final run in wordEmphasis(chunk)) {
      _expect(
        run.start >= last && run.start < run.end && run.end <= chunk.length,
        'Invalid text range',
      );
      _expect(
        !chunk
            .substring(run.start, run.end)
            .runes
            .any((rune) => rune >= 0xd800 && rune <= 0xdfff),
        'Broken surrogate',
      );
      last = run.end;
    }
  }
}

void main() => checkEmphasis();
