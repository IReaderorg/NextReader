import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../../security/security_controller.dart';
import '../../sources/domain/source_video.dart';
import '../../translation/translation.dart';
import '../domain/offline_media.dart';
import '../domain/subtitles.dart';
import '../video_services.dart';
import 'caption_appearance.dart';
import 'video_redirect.dart';
import 'video_surface.dart';

part 'personal_captions.dart';
part 'subtitle_appearance.dart';
part 'subtitle_options.dart';

/// Preserve the original slot order and labels for matching across servers.
/// Only the visible choices need localized numbers for blanks and collisions.
List<String> sourceCaptionLabels(AppStrings s, List<String> tracks) {
  if (tracks.isEmpty || tracks.length == 1 && tracks.first.trim().isNotEmpty) {
    return tracks;
  }
  final seen = <String>{};
  final repeated = <String>{};
  for (final track in tracks) {
    final name = track.trim();
    if (name.isEmpty || !seen.add(name)) repeated.add(name);
  }
  if (repeated.isEmpty) return tracks;
  return [
    for (final (index, track) in tracks.indexed)
      if (track.trim().isEmpty)
        s.offlineCaptionTrack(s.formatNumber(index + 1))
      else if (repeated.contains(track.trim()))
        s.offlineTrackLabel(s.formatNumber(index + 1), track)
      else
        track,
  ];
}

enum _Problem {
  local,
  remote,
  translation,
  translationLimit,
  replacement,
  personal,
}

enum _CaptionMode { original, translated, bilingual }

typedef _PickedOriginal = ({List<SubtitleCue> cues, int delay});
typedef _FailedCaption = ({
  PlaybackLease lease,
  int index,
  DateTime? reviewUntil,
});

// One bounded set of lines for one cue list. The original timing and current
// playback position belong to the track, not to a translation attempt.
final class _CaptionTranslation {
  _CaptionTranslation(this.target, this.configuration);

  final String target;
  final int? configuration;
  final batches = <int, List<String>>{};
  int completed = 0;
  int units = 0;
  bool limited = false;
  bool delivering = false;

  void add(int batch, List<String> lines, int length) {
    batches[batch] = List.unmodifiable(lines);
    units += length;
    completed += lines.length;
  }
}

/// Per-playback view state. The decoder owns the timed text track and Rust
/// owns document parsing, credentials, translation and provider limits.
class SubtitleControls extends ChangeNotifier {
  SubtitleControls(this._view, [this._reader = subtitleReader]);

  final VideoControls _view;
  final SubtitleReader _reader;
  SubtitleTranslationSession? _session;
  List<SubtitleCue> _cues = const [];
  int _revision = 0;
  int _loadId = 0;
  int _displayId = 0;
  ({int request, int before})? _pendingDelay;
  int _focused = 0;
  int? _incomingFocus;
  final focused = ValueNotifier<int>(0);
  List<SubtitleCue> get cues => _cues;
  int get delay => _delay;
  static const maxDelay = 5000;
  int get timingTrack => _loadId;

  // Expire an open approval with the offer even on a long-lived ticket.
  DateTime? reviewDeadline(DateTime? ticketExpiry) {
    final until = _failedSourceTrack?.reviewUntil;
    if (_problem != _Problem.remote || until == null) return null;
    return ticketExpiry != null && ticketExpiry.isBefore(until)
        ? ticketExpiry
        : until;
  }

  bool get transcriptReady =>
      !_disposed &&
      _view.ready &&
      !_working &&
      !_applyingTranslation &&
      _pendingDelay == null;
  bool get canAdjustTiming => visible && transcriptReady;
  bool canAlignCue(int index) =>
      canAdjustTiming &&
      index >= 0 &&
      index < _cues.length &&
      _cues[index].startMs >= 0 &&
      _cues[index].endMs > _cues[index].startMs;
  bool get transcriptSelected => _sourceIndex == -2;
  int? _sourceIndex;
  int _installedTracks = 0;
  int? get _selectedIndex {
    final index = _sourceIndex;
    // Native track slots can be reused without a quality change. Preserve
    // installed cues as a separate choice until a current slot is selected.
    if (index != null &&
        index <= -3 &&
        _installedTracks != _view.trackChanges.value) {
      return -1;
    }
    return index;
  }

  int _editionRevision = 0;
  int _privacyRevision = 0;
  String? _alternativeName;
  // An absent provider index alone does not establish that the user picked
  // this track. Only a file pick or our own saved copy can ever be persisted.
  bool _picked = false;
  // Keep just the last explicitly picked original for this media item. Never
  // carry translation sessions, saved-file permissions or provider tracks.
  _PickedOriginal? _lastPicked;
  String? _restored;
  static const _batchSize = 12;
  static const _textBudget = 2 * 1024 * 1024;
  _CaptionTranslation? _translation, _previous, _pending;
  // An unfinished replacement stays separate from the lines currently
  // installed on the decoder. Never mix languages or glossary revisions.
  _CaptionTranslation? get _unfinished =>
      _pending ??
      (_configuration != null && !_hasTranslation ? _translation : null);
  int _reviewId = 0;
  bool _reviewing = false;
  bool _applyingTranslation = false;
  int _translationRevision = 0;
  int get translationRevision => _translationRevision;
  int get _completed => _translation?.completed ?? 0;
  int? get _configuration => _translation?.configuration;
  String? get _target => _translation?.target;
  Map<int, List<String>> get _translated => _translation?.batches ?? const {};
  final _progress = ValueNotifier<int>(0);
  final translationBatch = ValueNotifier<int?>(null);

  String? translationAt(int index) {
    if (!visible || !_showTranslation || index < 0 || index >= _cues.length) {
      return null;
    }
    final lines = _translated[index ~/ _batchSize];
    return lines == null ? null : lines[index % _batchSize];
  }

  bool get bilingual => visible && _showTranslation && _bilingual;

  ({bool translated, bool bilingual}) get transcriptLayout =>
      (translated: visible && _showTranslation, bilingual: bilingual);

  ({int start, int end})? get changedCues {
    final batch = translationBatch.value;
    if (batch == null || !visible || !_showTranslation) return null;
    final start = batch * _batchSize;
    return (start: start, end: start + (_translated[batch]?.length ?? 0));
  }

  void _forgetTranslation() {
    _translation = _previous = _pending = null;
    _applyingTranslation = false;
    _translationRevision++;
    _progress.value = 0;
    translationBatch.value = null;
    _showTranslation = _bilingual = false;
  }

  _Problem? _problem;
  _FailedCaption? _failedSourceTrack;
  bool _visible = false;
  bool _working = false;
  bool _sending = false;
  bool _showTranslation = false;
  bool _bilingual = false;
  bool _disposed = false;
  // The preview tile can be recycled or reopened while preferences save.
  bool _savingAppearance = false;

  void _setSavingAppearance(bool saving) {
    _savingAppearance = saving;
    if (!_disposed) notifyListeners();
  }

  int _delay = 0;

  bool get visible => _visible && _cues.isNotEmpty;
  bool get _hasTranslation => _completed == _cues.length && _target != null;

  bool _manual = false;
  int _automatic = 0;
  bool _loadingAutomatic = false;

  /// Called only after a separate provider lookup has been approved.
  int? preferredTrack(BuildContext context, List<String> languages) => _match(
    ReadingScope.maybeOf(context)?.captionLanguage ?? 'en',
    context.l10n,
    languages,
  );

  // Media track labels may use either of the ISO 639-2 codes for a
  // language in the picker. Keep the original labels for display.
  static const _trackLanguages = {
    'ara': 'ar',
    'ben': 'bn',
    'chi': 'zh',
    'deu': 'de',
    'eng': 'en',
    'fas': 'fa',
    'fin': 'fi',
    'fra': 'fr',
    'fre': 'fr',
    'ger': 'de',
    'hin': 'hi',
    'hrv': 'hr',
    'hun': 'hu',
    'ind': 'id',
    'ita': 'it',
    'jpn': 'ja',
    'kor': 'ko',
    'mal': 'ml',
    'may': 'ms',
    'msa': 'ms',
    'per': 'fa',
    'pol': 'pl',
    'por': 'pt',
    'ron': 'ro',
    'rum': 'ro',
    'rus': 'ru',
    'sin': 'si',
    'slk': 'sk',
    'slo': 'sk',
    'spa': 'es',
    'tha': 'th',
    'tur': 'tr',
    'ukr': 'uk',
    'uzb': 'uz',
    'vie': 'vi',
    'zho': 'zh',
  };

  static int? _match(
    String preferred,
    AppStrings strings,
    List<String> labels,
  ) {
    if (preferred.isEmpty) return null;
    final tag = preferred.toLowerCase().replaceAll('_', '-');
    final language = tag.split('-').first;
    final name = strings.languageName(preferred).toLowerCase();
    int? exact, fallback;
    var ambiguous = false;
    for (final (index, label) in labels.indexed) {
      final value = label.trim().toLowerCase().replaceAll('_', '-');
      if (value == tag) {
        if (exact != null) return null;
        exact = index;
        continue;
      }
      final code = value.split(' (').first;
      final primary = code.split('-').first;
      final sameLanguage = (_trackLanguages[primary] ?? primary) == language;
      // Keep simplified and traditional script choices distinct.
      final compatible =
          language != 'zh' ||
          !code.contains('-') ||
          AppStrings.localeFor(code.replaceFirst(primary, language)) ==
              AppStrings.localeFor(tag);
      if (value == name ||
          value.startsWith('$name (') ||
          sameLanguage && compatible) {
        ambiguous = fallback != null;
        fallback = index;
      }
    }
    return exact ?? (ambiguous ? null : fallback);
  }

  /// Give the open picker exclusive access to the decoder. An already
  /// submitted final chunk has to finish before another track can replace it.
  void manualSelection() {
    _manual = true;
    ++_automatic;
    if (_loadingAutomatic && _working && !_sending) {
      ++_loadId;
      _working = _loadingAutomatic = false;
      _view.cancelText();
      notifyListeners();
    }
  }

  /// Only the existing playback lease and the decoder are eligible here.
  /// Alternative providers always require their own explicit consent.
  Future<void> autoSelect({
    required String preferred,
    int? initialTrack,
    required AppStrings strings,
    required PlaybackLease? lease,
    required List<String> languages,
    required bool Function() current,
  }) async {
    // A choice on Details is scoped to the opened rendition. Never use
    // its index for a different decoder track or as provider-search consent.
    if (initialTrack != null &&
        (lease == null ||
            initialTrack < 0 ||
            initialTrack >= languages.length ||
            _failedSourceTrack != null)) {
      return;
    }
    if ((preferred.isEmpty && initialTrack == null) ||
        _disposed ||
        _manual ||
        _working ||
        _cues.isNotEmpty ||
        !_view.ready ||
        !current()) {
      return;
    }
    final attempt = ++_automatic;
    bool valid() =>
        !_disposed &&
        !_manual &&
        attempt == _automatic &&
        lease?.closing != true &&
        current();
    if (!valid()) return;
    final source = lease == null || _failedSourceTrack != null
        ? null
        : initialTrack ?? _match(preferred, strings, languages);
    // Track notifications during a cue read are coalesced by _working.
    // Re-match the settled native list if that read lost its slot. Never
    // repeat a source request, a failed stable read or a manual choice.
    while (valid() && _cues.isEmpty && !_working) {
      final tracks = _view.trackChanges.value;
      final embedded = source == null
          ? await _view.trackNames(preferLanguage: true)
          : const <String>[];
      bool eligible() =>
          valid() && (source != null || tracks == _view.trackChanges.value);
      if (!eligible()) return;
      final index = source ?? _match(preferred, strings, embedded);
      if (index == null) return;
      _loadingAutomatic = true;
      try {
        await _load(
          selecting: eligible,
          lease: lease,
          index: source ?? -3 - index,
          alternativeName: source == null
              ? embedded[index]
              : sourceCaptionLabels(strings, languages)[index],
        );
      } finally {
        if (attempt == _automatic) _loadingAutomatic = false;
      }
      if (source != null || tracks == _view.trackChanges.value) return;
    }
  }

  // The downloaded track remains usable across quality switches. Its old
  // index must never be treated as an index in a different rendition.
  void qualityChanged() {
    ++_automatic;
    _loadingAutomatic = false;
    ++_editionRevision;
    _forgetFailure();
    pauseTranslation();
    if (!_sending) {
      ++_loadId;
      _working = false;
      _view.cancelText();
    }
    if (_sourceIndex != null) _sourceIndex = -1;
    notifyListeners();
  }

  void seek(int index) {
    if (_sending && !_disposed) {
      _incomingFocus = index;
      return;
    }
    if (!_disposed && index >= 0 && index < _cues.length) {
      _focused = index;
      focused.value = index;
    }
  }

  void _stop() {
    _reviewId++;
    _reviewing = false;
    _view.abortTranslation();
    _session?.close();
    _session = null;
    _progress.value = _completed;
  }

  void pauseTranslation() {
    if (_disposed ||
        (_session == null && !_reviewing && !_applyingTranslation)) {
      return;
    }
    _stop();
    if (_completed == 0 && _showTranslation) {
      _showTranslation = false;
      _update();
    } else {
      notifyListeners();
    }
  }

  void _forgetFailure() {
    if (_failedSourceTrack != null && _problem == _Problem.remote) {
      _problem = null;
    }
    _failedSourceTrack = null;
  }

  void privacyChanged() {
    manualSelection();
    ++_privacyRevision;
    _forgetFailure();
    _lastPicked = null;
    _pending = _previous = null;
    pauseTranslation();
  }

  void reset({bool clear = true}) {
    ++_automatic;
    _manual = _loadingAutomatic = false;
    ++_revision;
    ++_loadId;
    _stop();
    _view.cancelText();
    _cues = const [];
    _pendingDelay = null;
    _incomingFocus = null;
    _focused = _delay = 0;
    _forgetTranslation();
    _sourceIndex = null;
    _alternativeName = null;
    _picked = false;
    _lastPicked = null;
    _restored = null;
    _problem = null;
    _failedSourceTrack = null;
    _visible = _working = _sending = false;
    if (clear) unawaited(_view.resetCaptions().catchError((Object _) {}));
    if (!_disposed) {
      focused.value = 0;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    reset(clear: false);
    focused.dispose();
    _progress.dispose();
    translationBatch.dispose();
    super.dispose();
  }

  bool _current(int revision) => !_disposed && revision == _revision;

  Future<void> _display() => _view.display(
    visible: _visible,
    translated: _showTranslation,
    bilingual: _bilingual,
    delay: _delay,
  );

  void previewDelay(double value) {
    _delay = value.round();
    notifyListeners();
  }

  // Use the unshifted cue time. The position-only helper also returns zero
  // on a failed read, so require a real playback window before accepting it.
  Future<int?> alignmentDelay(int index) async {
    if (!canAlignCue(index)) return null;
    final cue = _cues[index];
    final track = _loadId;
    final display = _displayId;
    final previous = _delay;
    final sample = await _view.playbackWindow();
    if (!canAdjustTiming ||
        track != _loadId ||
        display != _displayId ||
        previous != _delay ||
        index >= _cues.length ||
        _cues[index] != cue ||
        sample.durationMs <= 0 ||
        sample.positionMs < 0 ||
        sample.positionMs >= sample.durationMs) {
      return null;
    }
    return sample.positionMs - cue.startMs;
  }

  Future<bool> applyDelay(int value) async {
    if (!canAdjustTiming || value.abs() > maxDelay) return false;
    if (_delay == value) return true;
    final previous = _delay;
    _delay = value;
    return _sendDisplay(restoreDelay: previous);
  }

  void _update() => unawaited(_sendDisplay());

  Future<bool> _sendDisplay({int? restoreDelay, VoidCallback? rollback}) async {
    final request = ++_displayId;
    final revision = _revision;
    // Search results must not seek using an optimistic delay that the
    // decoder could still reject. A newer display includes the same delay.
    final before = _pendingDelay?.before ?? restoreDelay;
    if (before != null) _pendingDelay = (request: request, before: before);
    notifyListeners();
    try {
      await _display();
      return _current(revision) && request == _displayId;
    } catch (_) {
      if (!_current(revision) || request != _displayId) return false;
      if (before != null) _delay = before;
      rollback?.call();
      _problem = _Problem.remote;
      if (before == null) notifyListeners();
      return false;
    } finally {
      if (_pendingDelay?.request == request) {
        _pendingDelay = null;
        if (!_disposed) notifyListeners();
      }
    }
  }

  Future<void> _load({
    PlaybackLease? lease,
    int? index,
    List<SubtitleCue>? transcript,
    String? alternativeName,
    Future<List<SubtitleCue>?> Function()? alternative,
    ({PersonalCaptions captions, String revision})? personal,
    _PickedOriginal? original,
    bool Function()? selecting,
    bool Function()? allowed,
  }) async {
    if (_working ||
        _applyingTranslation ||
        _disposed ||
        !_view.ready ||
        allowed?.call() == false ||
        selecting?.call() == false ||
        original != null && !identical(original.cues, _lastPicked?.cues)) {
      return;
    }
    if (alternative == null &&
        index != null &&
        _selectedIndex == index &&
        _cues.isNotEmpty) {
      _setDisplay(true);
      return;
    }
    final request = ++_loadId;
    final edition = _editionRevision;
    final tracks = _view.trackChanges.value;
    final privacy = _privacyRevision;
    bool owns() => !_disposed && request == _loadId;
    // Once the last chunk is sent the decoder may already have swapped.
    // Closing a picker then must not leave the old Dart track attached.
    bool current() =>
        owns() &&
        privacy == _privacyRevision &&
        allowed?.call() != false &&
        (_sending || selecting?.call() != false);
    // Bound the offer from the start of the read. A slow reply cannot
    // extend the host's pending decision by another review interval.
    DateTime? reviewUntil;
    if (lease?.canReviewRedirect == true && index != null) {
      reviewUntil = DateTime.now().add(VideoRedirectReview.offerLifetime);
    }
    _working = true;
    // Stop additional paid batches before opening the picker. A cancelled
    // selection keeps accepted lines and can only resume by explicit review.
    pauseTranslation();
    _problem = null;
    _failedSourceTrack = null;
    notifyListeners();
    try {
      final List<SubtitleCue>? rows;
      var picked = false;
      var previousDelay = _delay;
      if (original != null) {
        rows = original.cues;
        picked = true;
      } else if (personal != null) {
        rows = personal.captions.cues;
      } else if (alternative != null) {
        rows = await alternative();
      } else if (transcript != null) {
        rows = transcript;
      } else if (index == null) {
        rows = await _reader.pick();
        picked = true;
      } else if (index <= -3) {
        final chunks = await _view.embedded(-3 - index);
        if (!current()) return;
        rows = chunks.isEmpty ? const [] : await _reader.embedded(chunks);
      } else {
        rows = await _reader.source(lease!.address, index);
      }
      // A decoder or empty-track error can be retried, but it was not a
      // redirect failure and must not claim a pending media decision.
      reviewUntil = null;
      if (!current() || rows == null) return;
      if (rows.isEmpty) throw StateError('video.emptyTrack');
      // Do not hand a full-length film's cue list to a WebView in one call.
      for (var start = 0; start < rows.length; start += 96) {
        if (!current()) return;
        final stop = (start + 96).clamp(0, rows.length);
        if (stop == rows.length) {
          // A late command for the old track cannot confirm an optimistic
          // delay after this last chunk has replaced the decoder's cues.
          previousDelay = _pendingDelay?.before ?? _delay;
          _sending = true;
          ++_revision;
          _stop();
          _incomingFocus = null;
        }
        await _view.append(
          rows.sublist(start, stop),
          first: start == 0,
          last: stop == rows.length,
        );
        if (stop < rows.length) await Future<void>.delayed(Duration.zero);
      }
      if (!current()) {
        // The last append may have completed while the panel was closing.
        if (owns()) reset();
        return;
      }
      // The decoder swaps only on the last chunk. Keep its previous track,
      // timing and any cached translations usable if staging failed.
      if (picked) {
        _lastPicked = null;
      } else if (_picked) {
        _lastPicked = (cues: _cues, delay: previousDelay);
      }
      _pendingDelay = null;
      _cues = rows;
      // The final append can finish after a replacement decoder is ready.
      // Keep its installed cues, but never claim the new edition's slot.
      _sourceIndex = index == null || edition == _editionRevision ? index : -1;
      _installedTracks = tracks;
      _alternativeName = alternativeName;
      _picked = picked;
      _restored = personal?.revision;
      _visible = true;
      _forgetTranslation();
      _delay = original?.delay ?? personal?.captions.delayMs ?? 0;
      _focused = (_incomingFocus ?? 0).clamp(0, rows.length - 1);
      focused.value = _focused;
      if (personal != null || _delay != 0) {
        try {
          await _display();
        } catch (_) {
          // A new decoder track always starts unshifted. Keep its controls
          // usable for a retry if the saved delay couldn't be applied.
          if (owns()) _delay = 0;
          rethrow;
        }
        if (personal != null &&
            personal.captions.translated.isNotEmpty &&
            current()) {
          await _restoreTranslation(personal.captions, current);
        }
        if (current()) {
          _focused = (_incomingFocus ?? _focused).clamp(0, rows.length - 1);
          focused.value = _focused;
        } else if (owns()) {
          reset();
        }
      }
    } catch (_) {
      if (current()) {
        if (edition == _editionRevision &&
            lease != null &&
            !lease.closing &&
            index != null &&
            (index >= 0 || alternative != null)) {
          _failedSourceTrack = (
            lease: lease,
            index: index,
            reviewUntil: reviewUntil,
          );
        }
        _problem = personal != null
            ? _Problem.personal
            : index == null
            ? _Problem.local
            : _Problem.remote;
      }
    } finally {
      if (owns()) {
        _incomingFocus = null;
        _sending = _working = false;
        notifyListeners();
      }
    }
  }

  Future<void> _restoreTranslation(
    PersonalCaptions saved,
    bool Function() current,
  ) async {
    // Restore only the cache already approved for this file. No translation
    // session, provider settings, or network access are needed to display it.
    final lines = saved.translated;
    if (lines.length != _cues.length || saved.target == null) {
      _problem = _Problem.personal;
      return;
    }
    final restored = _CaptionTranslation(saved.target!, null);
    try {
      for (var start = 0; start < lines.length; start += _batchSize) {
        if (!current()) return;
        final batch = lines.sublist(
          start,
          (start + _batchSize).clamp(0, lines.length),
        );
        final units = batch.fold<int>(0, (total, text) => total + text.length);
        if (restored.units + units > _textBudget) {
          _forgetTranslation();
          _problem = _Problem.translationLimit;
          await _view.clearTranslations().catchError((Object _) {});
          return;
        }
        await _view.translated(start, batch);
        if (!current()) return;
        restored.add(start ~/ _batchSize, batch, units);
        if (restored.completed % 96 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
      }
      if (!current()) return;
      _translation = restored;
      _progress.value = _completed;
      _showTranslation = true;
      await _display();
    } catch (_) {
      if (current()) {
        _forgetTranslation();
        _problem = _Problem.personal;
        await _view.clearTranslations().catchError((Object _) {});
      }
    }
  }

  void _setDisplay(bool show, {_CaptionMode? mode}) {
    if (_disposed || _working || _applyingTranslation || !_view.ready) return;
    final visibleBefore = _visible;
    final translatedBefore = _showTranslation;
    final bothBefore = _bilingual;
    if (!show || mode == _CaptionMode.original) _stop();
    _visible = show;
    // Off hides the track without changing the last usable language mode.
    if (mode != null) {
      _showTranslation = mode != _CaptionMode.original;
      if (_showTranslation) _bilingual = mode == _CaptionMode.bilingual;
    } else if (!show && _completed == 0) {
      _showTranslation = false;
    }
    _problem = null;
    _failedSourceTrack = null;
    unawaited(
      _sendDisplay(
        rollback: () {
          _visible = visibleBefore;
          _showTranslation =
              translatedBefore && (_completed > 0 || _session != null);
          _bilingual = bothBefore;
        },
      ),
    );
  }

  _CaptionMode get _mode => !_showTranslation
      ? _CaptionMode.original
      : _bilingual
      ? _CaptionMode.bilingual
      : _CaptionMode.translated;

  void _selectMode(BuildContext context, _CaptionMode mode) {
    if (_working ||
        _applyingTranslation ||
        _disposed ||
        _cues.isEmpty ||
        mode == _mode) {
      return;
    }
    if (mode == _CaptionMode.original || _showTranslation) {
      _setDisplay(true, mode: mode);
    } else {
      unawaited(_translate(context, both: mode == _CaptionMode.bilingual));
    }
  }

  // Stage a replacement (or a previous, possibly partial translation) on
  // this exact track. Only a decoder commit changes the transcript or target.
  Future<void> _applyTranslation(
    _CaptionTranslation next, {
    required bool both,
    SubtitleTranslationSession? session,
  }) async {
    if (_disposed ||
        _working ||
        _reviewing ||
        _translation?.delivering == true ||
        _applyingTranslation ||
        !_view.ready) {
      return;
    }
    final revision = _revision;
    final review = _reviewId;
    final before = _translation;
    bool current() =>
        _current(revision) &&
        review == _reviewId &&
        (session == null || identical(_session, session) && session.active);
    _applyingTranslation = true;
    notifyListeners();
    try {
      final committed = await _view.replaceTranslation(
        count: _cues.length,
        completed: next.completed,
        units: next.units,
        bilingual: both,
        batches: next.batches.entries.map(
          (entry) => (start: entry.key * _batchSize, lines: entry.value),
        ),
        current: current,
      );
      if (!_current(revision)) return;
      if (!committed) {
        if (current()) {
          _problem = _Problem.replacement;
        }
        return;
      }
      _previous = identical(next, _pending) && (before?.completed ?? 0) > 0
          ? before
          : null;
      _pending = null;
      _translation = next;
      _showTranslation = true;
      _bilingual = both;
      _translationRevision++;
      translationBatch.value = null;
      _problem = null;
    } catch (_) {
      if (current()) {
        _problem = _Problem.replacement;
      }
    } finally {
      if (_current(revision)) {
        _applyingTranslation = false;
        _progress.value = _completed;
        notifyListeners();
      }
    }
  }

  Future<void> _translate(
    BuildContext context, {
    bool review = false,
    bool? both,
    _CaptionTranslation? resume,
  }) async {
    if (_disposed ||
        _working ||
        _applyingTranslation ||
        _reviewing ||
        _translation?.delivering == true ||
        _cues.isEmpty ||
        _session != null ||
        resume != null && !identical(resume, _unfinished)) {
      return;
    }
    if (!review && _completed > 0 && _target != null) {
      // Showing previously translated lines is local, even after an
      // interrupted batch. Only an explicit retry can request more.
      _setDisplay(
        true,
        mode: (both ?? _bilingual)
            ? _CaptionMode.bilingual
            : _CaptionMode.translated,
      );
      return;
    }
    final revision = _revision;
    final track = _loadId;
    final showBoth = both ?? _bilingual;
    final route = ModalRoute.of(context);
    final request = ++_reviewId;
    _reviewing = true;
    final SubtitleTranslationSession? approval;
    try {
      approval = await approveSubtitleTranslation(context);
    } finally {
      if (request == _reviewId) _reviewing = false;
    }
    if (approval == null) return;
    final session = approval;
    if (request != _reviewId ||
        !_current(revision) ||
        _working ||
        _applyingTranslation ||
        !_view.ready ||
        !session.active ||
        !context.mounted ||
        _session != null ||
        track != _loadId ||
        route?.isCurrent == false ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      session.close();
      return;
    }
    bool matches(_CaptionTranslation? version) =>
        version?.target == session.target &&
        version?.configuration == session.revision;
    if (resume != null &&
        (!identical(resume, _unfinished) || !matches(resume))) {
      session.close();
      notify(context, context.l10n.listeningCaptionReviewChanged);
      return;
    }
    final draft = matches(_pending)
        ? _pending!
        : matches(_translation)
        ? _translation!
        : _CaptionTranslation(session.target, session.revision);
    if (draft.limited) {
      session.close();
      notify(context, context.l10n.videoTranslateLimit);
      return;
    }
    _session = session;
    bool ownsTrack() => _current(revision) && identical(_session, session);
    final replacement =
        identical(draft, _pending) ||
        !identical(draft, _translation) && _completed > 0;
    _pending = replacement ? draft : null;
    try {
      _problem = null;
      _progress.value = draft.completed;
      if (replacement) {
        notifyListeners();
      } else {
        _translation = draft;
        _bilingual = showBoth;
        _showTranslation = _visible = true;
        _update();
      }
      // Prefer the scene the user is watching. A seek changes only the
      // next batch and never starts concurrent requests to the provider.
      const size = _batchSize;
      final batches = (_cues.length + size - 1) ~/ size;
      var batch = _focused ~/ size;
      var lastFocus = batch;
      while (ownsTrack() && session.active && draft.batches.length < batches) {
        final scene = _focused ~/ size;
        if (scene != lastFocus) {
          // A normal cue change inside a translated run must not repeatedly
          // scan all the way to its end. Reprioritize a seek or a new gap.
          if (scene != lastFocus + 1 || !draft.batches.containsKey(scene)) {
            batch = scene;
          }
          lastFocus = scene;
        }
        while (draft.batches.containsKey(batch)) {
          batch = (batch + 1) % batches;
        }
        final start = batch * size;
        final stop = (start + size).clamp(0, _cues.length);
        final translated = await session.translate([
          for (var i = start; i < stop; i++) _cues[i].text,
        ]);
        if (!ownsTrack() || !session.active) return;
        if (translated.length != stop - start ||
            translated.any((line) => line.trim().isEmpty)) {
          throw StateError('video.translation');
        }
        // The transcript and timed display share the same bounded, per-track
        // text. Retry never sends an already accepted batch to the provider.
        final units = translated.fold<int>(
          0,
          (total, text) => total + text.length,
        );
        if (draft.units + units > _textBudget) {
          draft.limited = true;
          _problem = replacement
              ? _Problem.replacement
              : _Problem.translationLimit;
          return;
        }
        if (!replacement) {
          // A pause closes the provider session immediately. Until the
          // decoder replies, this paid batch still belongs to its draft.
          draft.delivering = true;
          try {
            await _view.translated(start, translated);
          } catch (_) {
            if (ownsTrack() && session.active) {
              // Keep an accepted provider reply even if the decoder failed.
              // Share immutable lines with the installed version and retry
              // the handoff locally through the same atomic swap.
              _pending = _CaptionTranslation(draft.target, draft.configuration)
                ..batches.addAll(draft.batches)
                ..completed = draft.completed
                ..units = draft.units
                ..add(batch, translated, units);
              _problem = _Problem.replacement;
            }
            draft.delivering = false;
            if (!_disposed &&
                _session == null &&
                identical(draft, _translation)) {
              notifyListeners();
            }
            return;
          }
          draft.delivering = false;
        }
        // The decoder may already have accepted this batch when the user
        // paused. Publish that exact handoff, but never a late provider reply.
        if (!_current(revision) ||
            !identical(draft, replacement ? _pending : _translation) ||
            draft.batches.containsKey(batch)) {
          return;
        }
        draft.add(batch, translated, units);
        if (!replacement) translationBatch.value = batch;
        if (!ownsTrack() || !session.active) {
          if (_session == null) {
            _progress.value = _completed;
            notifyListeners();
          }
          return;
        }
        _progress.value = draft.completed;
        batch = (batch + 1) % batches;
      }
      if (replacement &&
          ownsTrack() &&
          session.active &&
          draft.completed == _cues.length) {
        await _applyTranslation(
          draft,
          both: _showTranslation ? _bilingual : showBoth,
          session: session,
        );
      }
    } catch (_) {
      if (ownsTrack()) {
        _problem = replacement ? _Problem.replacement : _Problem.translation;
      }
    } finally {
      session.close();
      if (ownsTrack()) {
        _session = null;
        _progress.value = _completed;
        if (replacement && !identical(_translation, draft)) {
          _problem ??= _Problem.replacement;
        } else if (!_hasTranslation) {
          if (_completed == 0) _showTranslation = false;
          _problem ??= _Problem.translation;
        }
        // Successful batches update the active cues in place. Re-sending
        // the same display also invalidates an open timing adjustment.
        if (replacement || _completed > 0 && _problem != _Problem.remote) {
          notifyListeners();
        } else {
          _update();
        }
      }
    }
  }
}

class SubtitlePanel extends StatefulWidget {
  const SubtitlePanel({
    super.key,
    required this.controls,
    required this.lease,
    required this.languages,
    this.embedded = const [],
    this.embeddedNames,
    this.showAlternatives = false,
    this.offline = false,
    this.seekable,
    this.canSelect,
    this.reviewRedirect,
    this.sourceExpiresAt,
    this.canSaveAppearance,
    required this.transcript,
  });

  final SubtitleControls controls;
  final PlaybackLease? lease;
  final List<String> languages;
  final List<String> embedded;
  final Future<List<String>>? embeddedNames;
  final bool showAlternatives;
  final bool offline;
  final bool? seekable;
  final bool Function()? canSelect;
  final ReviewVideoRedirect? reviewRedirect;
  final DateTime? sourceExpiresAt;
  bool get _exactTiming => seekable ?? (lease == null || offline);
  final bool Function(BuildContext)? canSaveAppearance;
  final List<SubtitleCue> transcript;

  @override
  State<SubtitlePanel> createState() => _SubtitlePanelState();

  Widget _build(
    BuildContext context,
    Widget? alternatives,
    _PersonalSection? personal,
    bool changingFile,
    List<String> embedded,
    ScrollController scroll,
    bool Function() selecting,
    int sourceSession,
    bool Function() sourceActive,
    void Function(int, int)? editTiming,
  ) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final state = controls;
    final reading = ReadingScope.maybeOf(context);
    final trackId = state.timingTrack;
    final displayId = state._displayId;
    final busy = state._working || state._applyingTranslation || changingFile;
    final loaded = state._cues.isNotEmpty;
    final sourceLabels = offline
        ? languages
        : sourceCaptionLabels(s, languages);
    final selected = state._selectedIndex;
    final tracks = state._view.trackChanges.value;
    final original = state._lastPicked;
    bool current() => selecting() && state.timingTrack == trackId;
    final issue = state._problem;
    final failed = state._failedSourceTrack;
    bool sourceCurrent() => current() && sourceActive();
    Future<void> loadSourceTrack(int index) async {
      if (!sourceCurrent() || index < 0 || index >= languages.length) return;
      // An installed track can be shown again without fetching its ticket.
      bool available() =>
          loaded && selected == index ||
          sourceExpiresAt?.isAfter(DateTime.now()) != false;
      if (!available()) {
        notify(context, s.videoExpired);
        return;
      }
      await state._load(
        selecting: () => selecting() && sourceActive() && available(),
        lease: lease,
        index: index,
        alternativeName: sourceLabels[index],
      );
    }

    final chosen = !state.visible
        ? s.off
        : state._alternativeName ??
              (state._picked ? s.videoLocalTrack : s.videoOriginalTrack);
    Widget track({
      required IconData icon,
      required String title,
      required bool active,
      required VoidCallback select,
      String? detail,
    }) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: detail == null ? null : Text(detail),
      selected: active,
      trailing: active ? const Icon(Icons.check_rounded) : null,
      enabled: !busy,
      onTap: busy
          ? null
          : () {
              if (current()) select();
            },
    );

    return Column(
      children: [
        Padding(
          padding: Space.gutter,
          child: Row(
            children: [
              Expanded(
                child: Text(
                  chosen.isEmpty
                      ? s.videoCaptions
                      : s.videoSubtitleList(chosen),
                  style: theme.textTheme.titleLarge,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              IconButton(
                tooltip: s.done,
                icon: const Icon(Icons.done_rounded),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        if (busy) const LinearProgressIndicator(),
        Expanded(
          child: ListView(
            controller: scroll,
            padding: Space.sheet,
            children: [
              if (issue != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: Space.md),
                    child: Text(
                      switch (issue) {
                        _Problem.local => s.videoCaptionError,
                        _Problem.personal => s.personalCaptionsUnavailable,
                        _Problem.remote => s.videoLoadTrackFailure,
                        _Problem.replacement =>
                          s.listeningCaptionReplacementFailed,
                        _Problem.translation =>
                          state._completed == 0
                              ? s.videoTranslateFailed
                              : s.videoTranslatePartial(
                                  s.formatNumber(
                                    state._completed *
                                        100 ~/
                                        state._cues.length,
                                  ),
                                ),
                        _Problem.translationLimit => s.videoTranslateLimit,
                      },
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ),
              if (!offline &&
                  issue == _Problem.remote &&
                  failed != null &&
                  identical(lease, failed.lease) &&
                  sourceActive())
                _CaptionRecovery(
                  key: ValueKey((
                    sourceSession,
                    trackId,
                    lease,
                    sourceExpiresAt,
                    reviewRedirect != null,
                  )),
                  failure: failed,
                  expiresAt: sourceExpiresAt,
                  review: reviewRedirect,
                  busy: busy,
                  current: () =>
                      sourceCurrent() &&
                      state._problem == _Problem.remote &&
                      state._failedSourceTrack == failed &&
                      !state._working &&
                      !state._applyingTranslation,
                  retry: failed.index >= 0 && failed.index < languages.length
                      ? () => loadSourceTrack(failed.index)
                      : null,
                ),
              SettingsGroup(
                children: [
                  track(
                    icon: Icons.subtitles_off_outlined,
                    title: s.off,
                    active: !state.visible,
                    select: () => state._setDisplay(false),
                  ),
                  if (loaded &&
                      (selected == null ||
                          selected == -1 ||
                          selected <= -3 && -3 - selected >= embedded.length) &&
                      personal?.ownsTrack != true)
                    track(
                      icon: Icons.description_outlined,
                      title:
                          state._alternativeName ??
                          (selected == null
                              ? s.videoLocalTrack
                              : s.videoOriginalTrack),
                      active: state.visible,
                      select: () => state._setDisplay(true),
                    ),
                  if (original != null)
                    track(
                      icon: Icons.description_outlined,
                      title: s.videoLocalTrack,
                      detail: s.videoOriginalTrack,
                      active: false,
                      select: () =>
                          state._load(original: original, selecting: selecting),
                    ),
                  if (offline && lease != null && languages.isNotEmpty)
                    track(
                      icon: Icons.subtitles_outlined,
                      title: languages.first.isEmpty
                          ? s.offlineCaptionTrack(s.formatNumber(1))
                          : languages.first,
                      detail: s.offlineMediaLocalTrack,
                      active: state.visible && selected == 0,
                      select: () => state._load(
                        selecting: selecting,
                        lease: lease,
                        index: 0,
                        alternativeName: languages.first.isEmpty
                            ? s.offlineCaptionTrack(s.formatNumber(1))
                            : languages.first,
                      ),
                    ),
                  ListTile(
                    leading: const Icon(Icons.folder_open_rounded),
                    title: Text(s.videoCaptionFile),
                    subtitle: Text(s.videoFileTypes),
                    enabled: !busy,
                    onTap: busy
                        ? null
                        : () {
                            if (current()) {
                              unawaited(state._load(selecting: selecting));
                            }
                          },
                  ),
                  ?alternatives,
                  if (reading != null && canSaveAppearance != null)
                    ListTile(
                      leading: const Icon(Icons.language_rounded),
                      title: Text(s.videoAutoCaptions),
                      subtitle: Text(
                        reading.captionLanguage.isEmpty
                            ? s.off
                            : s.languageName(reading.captionLanguage),
                      ),
                      enabled: !busy,
                      onTap: busy
                          ? null
                          : () => showLanguagePicker(
                              context,
                              selected: reading.captionLanguage,
                              title: s.videoAutoCaptions,
                              emptyLabel: s.off,
                              onSelected: (tag) async {
                                if (!context.mounted ||
                                    !current() ||
                                    canSaveAppearance!(context) != true) {
                                  return;
                                }
                                try {
                                  await reading.saveCaptionLanguage(tag);
                                } catch (_) {
                                  if (context.mounted && current()) {
                                    notify(
                                      context,
                                      context
                                          .l10n
                                          .listeningCaptionDefaultsFailed,
                                    );
                                  }
                                }
                              },
                            ),
                    ),
                ],
              ),
              const SizedBox(height: Space.md),
              ValueListenableBuilder<bool>(
                valueListenable: state._view.styling,
                builder: (context, styling, _) => _SubtitleAppearance(
                  controls: state,
                  canSave: canSaveAppearance,
                  enabled:
                      !busy &&
                      !styling &&
                      !state._savingAppearance &&
                      !state._disposed &&
                      state._view.ready,
                ),
              ),
              if (personal != null) ...[
                const SizedBox(height: Space.md),
                personal,
              ],
              if (state.visible) ...[
                const SizedBox(height: Space.lg),
                _translation(context, busy),
                if (seekable != false) ...[
                  const SizedBox(height: Space.lg),
                  _SubtitleTiming(
                    key: ValueKey(trackId),
                    controls: state,
                    enabled: !busy && state.canAdjustTiming,
                    edit: editTiming == null
                        ? null
                        : () => editTiming(trackId, displayId),
                  ),
                ],
              ],
              if (transcript.isNotEmpty ||
                  languages.isNotEmpty ||
                  embedded.isNotEmpty)
                const SizedBox(height: Space.lg),
              if (transcript.isNotEmpty)
                track(
                  icon: Icons.notes_rounded,
                  title: s.videoTranscript,
                  active: state.visible && state.transcriptSelected,
                  select: () => state._load(
                    selecting: selecting,
                    index: -2,
                    transcript: transcript,
                    alternativeName: s.videoTranscript,
                  ),
                ),
              if (!offline && lease != null)
                for (final (index, label) in sourceLabels.indexed)
                  track(
                    icon: Icons.subtitles_outlined,
                    title: label,
                    active: state.visible && selected == index,
                    select: () => loadSourceTrack(index),
                  ),
              if (embedded.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: Space.md),
                  child: Text(
                    s.videoEmbeddedHint,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              for (final (index, label) in embedded.indexed)
                track(
                  icon: Icons.closed_caption_outlined,
                  title: label.isEmpty
                      ? s.offlineCaptionTrack(s.formatNumber(index + 1))
                      : label,
                  detail: s.videoEmbedded,
                  active: state.visible && selected == -3 - index,
                  select: () => state._load(
                    selecting: () =>
                        selecting() && state._view.trackChanges.value == tracks,
                    index: -3 - index,
                    alternativeName: label.isEmpty
                        ? s.offlineCaptionTrack(s.formatNumber(index + 1))
                        : label,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _translation(BuildContext context, bool blocked) {
    final s = context.l10n;
    final state = controls;
    final loaded = state._cues.isNotEmpty;
    final session = state._session;
    final running = session != null;
    final busy = blocked || !running && state._translation?.delivering == true;
    final unfinished = state._unfinished;
    final staged = state._pending;
    final previous = state._previous;
    return SettingsGroup(
      children: [
        ValueListenableBuilder<int>(
          valueListenable: state._progress,
          builder: (context, completed, _) {
            final progress = loaded && state._cues.isNotEmpty
                ? completed / state._cues.length
                : 0.0;
            return Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.translate_rounded),
                  title: Text(s.subtitleTranslationTitle),
                  subtitle: Text(
                    !loaded
                        ? s.videoPickFirst
                        : session != null
                        ? s.listeningCaptionProgress(
                            session.target,
                            s.formatNumber((progress * 100).floor()),
                          )
                        : state._showTranslation && state._target != null
                        ? s.videoLanguageTrack(state._target!)
                        : s.videoOriginalTrack,
                  ),
                  trailing: !running || (busy && !state._applyingTranslation)
                      ? null
                      : IconButton(
                          tooltip: s.listeningPauseCaptions,
                          icon: const Icon(Icons.pause_rounded),
                          onPressed: () {
                            if (!identical(session, state._session)) return;
                            state.pauseTranslation();
                          },
                        ),
                ),
                if (running) LinearProgressIndicator(value: progress),
              ],
            );
          },
        ),
        Padding(
          padding: Space.gutter,
          child: Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              for (final mode in _CaptionMode.values)
                ChoiceChip(
                  label: Text(switch (mode) {
                    _CaptionMode.original => s.videoOriginalTrack,
                    _CaptionMode.translated => s.translated,
                    _CaptionMode.bilingual => s.videoOriginalAndTranslated,
                  }),
                  selected: state._mode == mode,
                  onSelected: busy || !loaded
                      ? null
                      : (_) => state._selectMode(context, mode),
                ),
            ],
          ),
        ),
        if (!running && loaded && unfinished != null) ...[
          ListTile(
            title: Text(
              s.listeningCaptionCount(
                unfinished.target,
                unfinished.completed,
                state._cues.length,
              ),
            ),
            subtitle:
                unfinished.limited &&
                    staged == null &&
                    state._problem != _Problem.translationLimit
                ? Text(s.videoTranslateLimit)
                : null,
          ),
          if (!unfinished.limited && unfinished.completed < state._cues.length)
            ListTile(
              enabled: !busy,
              leading: const Icon(Icons.refresh_rounded),
              title: Text(s.listeningResumeCaptions),
              onTap: busy
                  ? null
                  : () => unawaited(
                      state._translate(
                        context,
                        review: true,
                        resume: unfinished,
                      ),
                    ),
            ),
          if (staged != null && staged.completed > 0)
            ListTile(
              enabled: !busy,
              leading: const Icon(Icons.subtitles_outlined),
              title: Text(
                staged.completed == state._cues.length
                    ? s.listeningApplyCaptions
                    : s.listeningShowPartialCaptions,
              ),
              onTap: busy
                  ? null
                  : () {
                      if (!identical(staged, state._pending) ||
                          state._session != null ||
                          SecurityScope.maybeOf(context)?.sealed == true) {
                        return;
                      }
                      unawaited(
                        state._applyTranslation(staged, both: state._bilingual),
                      );
                    },
            ),
        ],
        if (!running && loaded && previous != null)
          ListTile(
            enabled: !busy,
            leading: const Icon(Icons.undo_rounded),
            title: Text(s.listeningRevertCaptions(previous.target)),
            onTap: busy
                ? null
                : () {
                    if (!identical(previous, state._previous) ||
                        state._session != null ||
                        SecurityScope.maybeOf(context)?.sealed == true) {
                      return;
                    }
                    unawaited(
                      state._applyTranslation(previous, both: state._bilingual),
                    );
                  },
          ),
        if (!running &&
            loaded &&
            (unfinished != null || state._showTranslation))
          ListTile(
            enabled: !busy,
            leading: const Icon(Icons.tune_rounded),
            title: Text(s.translationSettingsTitle),
            onTap: busy
                ? null
                : () => unawaited(state._translate(context, review: true)),
          ),
      ],
    );
  }
}

// One failure belongs to one ticket, track and active sheet generation.
// A capability on the lease alone does not mean a decision is outstanding.
class _CaptionRecovery extends StatefulWidget {
  const _CaptionRecovery({
    required super.key,
    required this.failure,
    required this.expiresAt,
    required this.review,
    required this.busy,
    required this.current,
    required this.retry,
  });

  final _FailedCaption failure;
  final DateTime? expiresAt;
  final ReviewVideoRedirect? review;
  final bool busy;
  final bool Function() current;
  final Future<void> Function()? retry;

  @override
  State<_CaptionRecovery> createState() => _CaptionRecoveryState();
}

class _CaptionRecoveryState extends State<_CaptionRecovery> {
  Timer? _ticket, _offer;
  bool _expired = false;
  bool _reviewing = false;
  bool get _pending => _offer?.isActive == true;
  bool get _active =>
      mounted &&
      !_expired &&
      !widget.failure.lease.closing &&
      widget.expiresAt?.isAfter(DateTime.now()) != false &&
      !widget.busy &&
      widget.current();

  @override
  void initState() {
    super.initState();
    _watchTicket();
    final until = widget.failure.reviewUntil;
    if (!_expired &&
        until != null &&
        widget.review != null &&
        until.isAfter(DateTime.now())) {
      unawaited(_check(until));
    }
  }

  void _watchTicket() {
    final remaining = widget.expiresAt?.difference(DateTime.now());
    if (remaining == null) return;
    if (remaining <= Duration.zero) {
      _expired = true;
      return;
    }
    // Browser timer delays must fit signed 32-bit milliseconds.
    const step = Duration(days: 24);
    if (remaining > step) {
      _ticket = Timer(step, () => setState(_watchTicket));
      return;
    }
    _ticket = Timer(
      remaining,
      () => setState(() {
        _expired = true;
        _offer?.cancel();
      }),
    );
  }

  Future<void> _check(DateTime until) async {
    if (!await VideoRedirectReview.hasPending(widget.failure.lease) ||
        !_active) {
      return;
    }
    final remaining = until.difference(DateTime.now());
    if (remaining <= Duration.zero) return;
    setState(() {
      _offer = Timer(remaining, () => setState(() => _offer = null));
    });
  }

  Future<void> _recover(bool redirect) async {
    if (!_active || _reviewing || redirect != _pending) return;
    if (redirect) {
      final review = widget.review;
      if (review == null) return;
      setState(() => _reviewing = true);
      bool current() => _active && _pending && _reviewing;
      try {
        // The player rechecks the pending origin and confirms the exact site.
        if (!await review(context, current) || !current()) return;
      } finally {
        if (mounted) {
          setState(() {
            _offer?.cancel();
            _reviewing = false;
          });
        }
      }
    }
    if (!mounted || !_active) return;
    final retry = widget.retry;
    if (retry != null) {
      await retry();
    } else if (redirect) {
      // An alternative still requires its own selection and consent.
      notify(context, context.l10n.videoRedirectRetry);
    }
  }

  @override
  void dispose() {
    _offer?.cancel();
    _ticket?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    if (_expired) return Text(s.videoExpired);
    final redirect = _pending;
    if (!redirect && widget.retry == null) return const SizedBox.shrink();
    return TextButton.icon(
      icon: Icon(redirect ? Icons.open_in_new_rounded : Icons.refresh_rounded),
      label: Text(redirect ? s.videoRedirectReview : s.retry),
      onPressed: widget.busy || _reviewing ? null : () => _recover(redirect),
    );
  }
}

class _SubtitleTiming extends StatefulWidget {
  const _SubtitleTiming({
    super.key,
    required this.controls,
    required this.enabled,
    required this.edit,
  });

  final SubtitleControls controls;
  final bool enabled;
  final VoidCallback? edit;

  @override
  State<_SubtitleTiming> createState() => _SubtitleTimingState();
}

class _SubtitleTimingState extends State<_SubtitleTiming> {
  int? _preview;

  @override
  void didUpdateWidget(_SubtitleTiming oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled || oldWidget.controls != widget.controls) {
      _preview = null;
    }
  }

  void _apply(int value) {
    if (!widget.enabled || !widget.controls.canAdjustTiming) return;
    setState(() => _preview = null);
    const limit = SubtitleControls.maxDelay;
    unawaited(widget.controls.applyDelay(value.clamp(-limit, limit)));
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final delay = _preview ?? widget.controls.delay;
    const limit = SubtitleControls.maxDelay;
    String label(int value) => value < 0
        ? s.listeningDelayEarlier(-value)
        : value > 0
        ? s.listeningDelayLater(value)
        : s.videoDelayValue(s.formatNumber(0));
    final canEdit = widget.enabled && _preview == null;
    return SettingsGroup(
      children: [
        ListTile(
          leading: widget.edit == null ? null : const Icon(Icons.edit_outlined),
          title: Text(s.videoSubtitleDelay),
          subtitle: Text(label(delay)),
          onTap: canEdit ? widget.edit : null,
          trailing: IconButton(
            tooltip: s.reset,
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: !canEdit || delay == 0 ? null : () => _apply(0),
          ),
        ),
        Row(
          children: [
            IconButton(
              tooltip: s.videoCaptionsEarlier,
              icon: const Icon(Icons.remove_rounded),
              onPressed: !canEdit || delay <= -limit
                  ? null
                  : () => _apply(delay - 100),
            ),
            Expanded(
              child: Slider(
                min: -limit.toDouble(),
                max: limit.toDouble(),
                divisions: 100,
                value: delay.clamp(-limit, limit).toDouble(),
                label: label(delay),
                semanticFormatterCallback: (value) => label(value.round()),
                onChanged: widget.enabled
                    ? (value) => setState(() => _preview = value.round())
                    : null,
                onChangeEnd: (value) {
                  if (_preview != null) _apply(value.round());
                },
              ),
            ),
            IconButton(
              tooltip: s.videoCaptionsLater,
              icon: const Icon(Icons.add_rounded),
              onPressed: !canEdit || delay >= limit
                  ? null
                  : () => _apply(delay + 100),
            ),
          ],
        ),
      ],
    );
  }
}
