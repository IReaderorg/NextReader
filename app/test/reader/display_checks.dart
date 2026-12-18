import 'dart:convert';

import 'package:nextreader/features/reader/domain/reader_options.dart';

void _check(bool result, String message) {
  if (!result) throw StateError(message);
}

void checkDisplayOptions() {
  const defaults = ReaderOptions();
  _check(
    !defaults.bionic && !defaults.showReadingTime && !defaults.reducedMotion,
    'Unexpected visual change on upgrade.',
  );
  _check(
    defaults.showScrollbar && defaults.dragMode == DragMode.full,
    'Scrollbar defaults differ from the source.',
  );
  final modified = defaults.copyWith(
    showReadingTime: true,
    reducedMotion: true,
    showScrollbar: false,
    dragMode: DragMode.thumb,
    selectable: !defaults.selectable,
    bionic: true,
    mode: ReadingMode.infinite,
  );
  final restored = ReaderOptions.restore(modified.encode());
  _check(
    !restored.showScrollbar &&
        restored.dragMode == DragMode.thumb &&
        restored.bionic &&
        restored.selectable != defaults.selectable,
    'Lost display controls on restart.',
  );
  _check(
    restored.transitions && !restored.animate && restored.showReadingTime,
    'Reduced motion must retain original page preference.',
  );
  _check(
    restored.copyWith(reducedMotion: false).animate,
    'Returning to normal should restore motion.',
  );
  _check(
    !restored.copyWith(reducedMotion: false, transitions: false).animate,
    'Page preference still applies with reduced motion off.',
  );
  final raw = jsonDecode(modified.encode()) as Map<String, dynamic>;
  for (final key in [
    'dragMode',
    'bionic',
    'showScrollbar',
    'showReadingTime',
    'selectable',
    'reducedMotion',
  ]) {
    raw[key] = <int>[1];
  }
  final recovered = ReaderOptions.restore(jsonEncode(raw));
  _check(
    recovered.mode == ReadingMode.infinite,
    'Malformed display fields lost reading mode.',
  );
  _check(
    recovered.showScrollbar &&
        recovered.dragMode == DragMode.full &&
        !recovered.bionic &&
        recovered.selectable == defaults.selectable,
    'Unsafe display options survived malformed preferences.',
  );
}

void main() => checkDisplayOptions();
