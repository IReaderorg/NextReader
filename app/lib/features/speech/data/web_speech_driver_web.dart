import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../domain/voices.dart';
import 'web_speech_controller.dart';

/// Browser Web Speech API (`window.speechSynthesis`) driver using `dart:js_interop`.
final class BrowserSpeechDriver implements WebSpeechDriver {
  // Retain the active utterance until it ends or is cancelled; Chromium can GC
  // unreferenced SpeechSynthesisUtterance objects and drop their callbacks.
  JSObject? _activeUtterance;

  JSObject? get _synth {
    final prop = globalContext.getProperty<JSAny?>('speechSynthesis'.toJS);
    if (prop == null || !prop.isA<JSObject>()) return null;
    return prop as JSObject;
  }

  JSFunction? get _utteranceCtor {
    final prop = globalContext.getProperty<JSAny?>(
      'SpeechSynthesisUtterance'.toJS,
    );
    if (prop == null || !prop.isA<JSFunction>()) return null;
    return prop as JSFunction;
  }

  @override
  bool get isSupported => _synth != null && _utteranceCtor != null;

  List<JSObject> _rawVoices(JSObject synth) {
    final result = synth.callMethod<JSAny?>('getVoices'.toJS);
    if (result == null || !result.isA<JSArray>()) return const [];
    final array = result as JSArray;
    final out = <JSObject>[];
    for (var i = 0; i < array.length; i++) {
      final item = array.getProperty<JSAny?>(i.toJS);
      if (item != null && item.isA<JSObject>()) {
        out.add(item as JSObject);
      }
    }
    return out;
  }

  String _stringProp(JSObject obj, String name) {
    final raw = obj.getProperty<JSAny?>(name.toJS);
    if (raw == null || !raw.isA<JSString>()) return '';
    return (raw as JSString).toDart;
  }

  bool _boolProp(JSObject obj, String name, {bool fallback = false}) {
    final raw = obj.getProperty<JSAny?>(name.toJS);
    if (raw == null || !raw.isA<JSBoolean>()) return fallback;
    return (raw as JSBoolean).toDart;
  }

  List<DeviceVoice> _decodeVoices(List<JSObject> raw) {
    final voices = <DeviceVoice>[];
    for (final v in raw) {
      final uri = _stringProp(v, 'voiceURI');
      final name = _stringProp(v, 'name');
      final lang = _stringProp(v, 'lang');
      final local = _boolProp(v, 'localService', fallback: true);
      final id = uri.isNotEmpty ? uri : name;
      if (id.isEmpty) continue;
      final tag = lang.isNotEmpty ? lang : 'und';
      voices.add(
        DeviceVoice(
          id: id,
          name: name.isNotEmpty ? name : id,
          language: tag,
          tag: tag,
          online: !local,
          installed: true,
        ),
      );
    }
    voices.sort(
      (a, b) => a.language == b.language
          ? a.label.compareTo(b.label)
          : a.language.compareTo(b.language),
    );
    return voices;
  }

  @override
  Future<List<DeviceVoice>> listVoices() async {
    final synth = _synth;
    if (synth == null) return const [];
    var raw = _rawVoices(synth);
    if (raw.isEmpty) {
      // Chromium populates speechSynthesis voices asynchronously on first call.
      final ready = Completer<void>();
      final listener = ((JSAny? _) {
        if (!ready.isCompleted) ready.complete();
      }).toJS;
      try {
        synth.callMethod<JSAny?>(
          'addEventListener'.toJS,
          'voiceschanged'.toJS,
          listener,
        );
        await ready.future.timeout(
          const Duration(milliseconds: 450),
          onTimeout: () {},
        );
      } catch (_) {
        // Ignore event-listener errors on older browser engines.
      } finally {
        try {
          synth.callMethod<JSAny?>(
            'removeEventListener'.toJS,
            'voiceschanged'.toJS,
            listener,
          );
        } catch (_) {}
      }
      raw = _rawVoices(synth);
    }
    return _decodeVoices(raw);
  }

  @override
  void speak({
    required String text,
    required double rate,
    required double pitch,
    String? voiceId,
    required void Function() onStart,
    required void Function() onEnd,
    required void Function(String error) onError,
  }) {
    final synth = _synth;
    final ctor = _utteranceCtor;
    if (synth == null || ctor == null) {
      onError('Browser speech synthesis is unavailable.');
      return;
    }
    if (_boolProp(synth, 'speaking') || _boolProp(synth, 'pending')) {
      synth.callMethod<JSAny?>('cancel'.toJS);
    }
    final utterance = ctor.callAsConstructor<JSObject>(text.toJS);
    _activeUtterance = utterance;
    utterance.setProperty('rate'.toJS, rate.toJS);
    utterance.setProperty('pitch'.toJS, pitch.toJS);
    if (voiceId != null && voiceId.isNotEmpty) {
      for (final voice in _rawVoices(synth)) {
        final uri = _stringProp(voice, 'voiceURI');
        final name = _stringProp(voice, 'name');
        if (uri == voiceId || name == voiceId) {
          utterance.setProperty('voice'.toJS, voice);
          final lang = _stringProp(voice, 'lang');
          if (lang.isNotEmpty) {
            utterance.setProperty('lang'.toJS, lang.toJS);
          }
          break;
        }
      }
    }
    utterance.setProperty('onstart'.toJS, ((JSAny? _) => onStart()).toJS);
    utterance.setProperty(
      'onend'.toJS,
      ((JSAny? _) {
        if (identical(_activeUtterance, utterance)) _activeUtterance = null;
        onEnd();
      }).toJS,
    );
    utterance.setProperty(
      'onerror'.toJS,
      ((JSAny? event) {
        if (identical(_activeUtterance, utterance)) _activeUtterance = null;
        var code = '';
        if (event != null && event.isA<JSObject>()) {
          code = _stringProp(event as JSObject, 'error');
        }
        // Canceling/interrupting an utterance is normal during pause/seek/stop.
        if (code == 'canceled' || code == 'interrupted') return;
        onError(
          code.isEmpty ? 'Speech synthesis error.' : 'Speech error: $code',
        );
      }).toJS,
    );
    synth.callMethod<JSAny?>('speak'.toJS, utterance);
  }

  @override
  void cancel() {
    _activeUtterance = null;
    final synth = _synth;
    if (synth != null &&
        (_boolProp(synth, 'speaking') || _boolProp(synth, 'pending'))) {
      synth.callMethod<JSAny?>('cancel'.toJS);
    }
  }
}
