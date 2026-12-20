// Synthetic values are inputs to the preview repository, never persisted.
String searchVolume(int index) =>
    'Chronicle Volume ${index.toString().padLeft(4, '0')}';
String shelfVolume(int index) => 'Volume ${index.toString().padLeft(4, '0')}';

String prose(int paragraphs) => List.generate(
  paragraphs,
  (i) =>
      '$i. A ferry follows the river past the stone steps. The lamps across the water grow brighter as the sky fades.',
  growable: false,
).join('\n');

bool allowedNonce(String value) => RegExp(r'^[0-9a-f]{32}$').hasMatch(value);

class Workload {
  const Workload({
    this.books = const int.fromEnvironment('RENDER_BOOKS', defaultValue: 10000),
    this.paragraphs = const int.fromEnvironment(
      'RENDER_PARAGRAPHS',
      defaultValue: 420,
    ),
    this.repeats = const int.fromEnvironment('RENDER_REPEATS', defaultValue: 3),
    this.scrollMs = const int.fromEnvironment(
      'RENDER_SCROLL_MS',
      defaultValue: 3000,
    ),
    this.idleSeconds = const int.fromEnvironment(
      'RENDER_IDLE_SECONDS',
      defaultValue: 5,
    ),
    this.sessionSeconds = const int.fromEnvironment(
      'RENDER_SESSION_SECONDS',
      defaultValue: 0,
    ),
    this.targetHz = const int.fromEnvironment('RENDER_HZ', defaultValue: 60),
    this.ticks = const int.fromEnvironment('RENDER_TICKS'),
    this.chrome = const bool.fromEnvironment('RENDER_CHROME'),
  });

  final bool chrome;
  final int books,
      paragraphs,
      repeats,
      scrollMs,
      idleSeconds,
      sessionSeconds,
      targetHz,
      ticks;

  bool get valid =>
      books >= 1000 &&
      books <= 30000 &&
      paragraphs >= 120 &&
      paragraphs <= 2000 &&
      repeats >= 1 &&
      repeats <= 10 &&
      scrollMs >= 500 &&
      scrollMs <= 10000 &&
      idleSeconds >= 2 &&
      idleSeconds <= 30 &&
      sessionSeconds >= 0 &&
      sessionSeconds <= 3600 &&
      targetHz >= 24 &&
      targetHz <= 240 &&
      ticks >= 0 &&
      ticks <= 100000;

  Map<String, int> get json => {
    'books': books,
    'queryBooks': 1000,
    'paragraphs': paragraphs,
    'repeats': repeats,
    'scrollMs': scrollMs,
    'idleSeconds': idleSeconds,
    'sessionSeconds': sessionSeconds,
    'targetHz': targetHz,
    if (chrome) 'chromeVersion': 1,
  };
}
