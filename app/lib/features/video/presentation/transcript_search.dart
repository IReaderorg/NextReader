part of 'video_timeline.dart';

/// One display rule for both the cue tile and its in-sheet find operation.
({String? original, String? translation}) _shownCue(
  List<SubtitleCue> rows,
  int index,
  SubtitleControls? captions,
) {
  final translation = captions?.translationAt(index);
  return (
    original: translation == null || captions?.bilingual == true
        ? rows[index].text
        : null,
    translation: translation,
  );
}

/// Holds only matching line numbers for the current view. No duplicate
/// transcript, persistence, player traffic or subscription to the playhead.
class _TranscriptSearch extends ChangeNotifier {
  _TranscriptSearch({
    required this.rows,
    required this.captions,
    required this.origin,
    required this.onJump,
  }) : _track = captions?.timingTrack,
       _layout = captions?.transcriptLayout,
       _translationRevision = captions?.translationRevision {
    captions?.translationBatch.addListener(_translated);
  }

  final List<SubtitleCue> rows;
  final SubtitleControls? captions;
  final int origin;
  final ValueChanged<int> onJump;
  final selected = ValueNotifier<int?>(null);
  final _hits = <int>[];
  int? _track;
  ({bool translated, bool bilingual})? _layout;
  int? _translationRevision;
  Timer? _timer;
  String _term = '';
  RegExp? _literal;
  int _revision = 0, _scanned = 0, _position = -1;
  late int _lastChoice = origin;
  bool _jumpWhenReady = false;
  bool get empty => _term.isEmpty;
  bool get busy => !empty && _scanned < rows.length;
  int get total => busy ? 0 : _hits.length;
  int get position => _position + 1;

  bool get _current {
    final owner = captions;
    return WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed &&
        (owner == null ||
            owner.transcriptReady &&
                identical(rows, owner.cues) &&
                _track == owner.timingTrack &&
                _layout == owner.transcriptLayout &&
                _translationRevision == owner.translationRevision);
  }

  // The decoder already accounts for the applied subtitle delay. Read its
  // current cue only on demand, without following every playback event.
  int get _origin => captions?.focused.value ?? origin;

  bool canActOn(int index) =>
      _current &&
      selected.value == index &&
      (busy || _position >= 0 && _hits[_position] == index) &&
      _literal != null &&
      _matches(index);

  void pause() => _jumpWhenReady = false;

  void change(String text) {
    final term = text.trim();
    if (term == _term) return;
    if (empty) _lastChoice = _origin;
    _term = term;
    _jumpWhenReady = true;
    _start(debounce: true);
  }

  void displayChanged() {
    final track = captions?.timingTrack;
    if (_track != track) {
      _track = track;
      pause();
    }
    final next = captions?.transcriptLayout;
    final revision = captions?.translationRevision;
    if (_layout == next && _translationRevision == revision) return;
    _layout = next;
    _translationRevision = revision;
    if (!empty) _start(debounce: false);
  }

  void _start({required bool debounce}) {
    final version = ++_revision;
    // A retry can briefly replace a translated result with its original.
    // Keep the user's choice independent of any temporary fallback hit.
    final anchor = debounce ? selected.value ?? _lastChoice : _lastChoice;
    if (debounce) _lastChoice = anchor;
    _timer?.cancel();
    _literal = null;
    _hits.clear();
    _scanned = 0;
    _position = -1;
    selected.value = null;
    notifyListeners();
    if (empty) return;
    _timer = Timer(
      debounce ? const Duration(milliseconds: 150) : Duration.zero,
      () {
        unawaited(_scan(version, anchor));
      },
    );
  }

  bool _matches(int index) {
    final text = _shownCue(rows, index, captions);
    return text.original != null && _literal!.hasMatch(text.original!) ||
        text.translation != null && _literal!.hasMatch(text.translation!);
  }

  Future<void> _scan(int version, int anchor) async {
    if (version != _revision) return;
    _literal = RegExp(
      RegExp.escape(_term),
      caseSensitive: false,
      unicode: true,
    );
    // Let a nearby hit open before a long prefix has been counted. Bound
    // the extra work to one scan block and keep the full index in cue order.
    const block = 128;
    int? revealed;
    void reveal(int index) {
      revealed = index;
      _lastChoice = index;
      selected.value = index;
      onJump(index);
    }

    if (anchor >= block && _jumpWhenReady && _current) {
      final end = (anchor + block).clamp(0, rows.length);
      for (var i = anchor; i < end; i++) {
        if (!_matches(i)) continue;
        reveal(i);
        break;
      }
    }
    while (_scanned < rows.length) {
      final end = (_scanned + block).clamp(0, rows.length);
      for (; _scanned < end; _scanned++) {
        if (_matches(_scanned)) _hits.add(_scanned);
      }
      if (_scanned < rows.length) {
        if (revealed == null &&
            _jumpWhenReady &&
            _hits.isNotEmpty &&
            _hits.last >= anchor &&
            _current) {
          reveal(_hits[_lowerBound(anchor)]);
        }
        await Future<void>.delayed(Duration.zero);
        if (version != _revision) return;
      }
    }
    _selectNear(selected.value ?? anchor);
    if (_jumpWhenReady && _position >= 0 && _current) {
      _lastChoice = _hits[_position];
      if (revealed != _lastChoice) onJump(_lastChoice);
    }
    _jumpWhenReady = false;
  }

  int _lowerBound(int cue) {
    var low = 0, high = _hits.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_hits[middle] < cue) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  void _selectNear(int anchor) {
    if (_hits.isEmpty) {
      _position = -1;
      selected.value = null;
    } else {
      final index = _lowerBound(anchor);
      _position = index == _hits.length ? 0 : index;
      selected.value = _hits[_position];
    }
    notifyListeners();
  }

  void _translated() {
    final range = captions?.changedCues;
    if (_literal == null || range == null) return;
    final early = selected.value;
    if (busy &&
        early != null &&
        early >= range.start &&
        early < range.end &&
        !_matches(early)) {
      selected.value = null;
    }
    if (range.start >= _scanned) return;
    // A translated batch can arrive out of order or during the initial
    // scan. Only amend lines already visited; the rest are read on demand.
    final end = range.end.clamp(range.start, _scanned);
    final first = _lowerBound(range.start);
    final last = _lowerBound(end);
    final matches = [
      for (var i = range.start; i < end; i++)
        if (_matches(i)) i,
    ];
    if (last - first == matches.length) {
      var unchanged = true;
      for (var i = 0; i < matches.length; i++) {
        if (_hits[first + i] != matches[i]) {
          unchanged = false;
          break;
        }
      }
      if (unchanged) return;
    }
    _hits.replaceRange(first, last, matches);
    if (!busy) _selectNear(_lastChoice);
  }

  void move(int delta) {
    if (!_current) return;
    if (empty && delta == 0 && captions != null) {
      onJump(_origin);
      return;
    }
    if (busy) {
      final early = selected.value;
      if (delta == 0 && early != null && canActOn(early)) {
        onJump(early);
        return;
      }
      _jumpWhenReady = true;
      return;
    }
    if (_hits.isEmpty) return;
    _position = (_position + delta) % _hits.length;
    _lastChoice = _hits[_position];
    selected.value = _lastChoice;
    notifyListeners();
    onJump(_lastChoice);
  }

  @override
  void dispose() {
    _revision++;
    _timer?.cancel();
    captions?.translationBatch.removeListener(_translated);
    selected.dispose();
    super.dispose();
  }
}
