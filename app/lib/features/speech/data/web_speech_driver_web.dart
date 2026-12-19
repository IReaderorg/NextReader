import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import '../domain/voices.dart';
import 'web_speech_controller.dart';
import 'web_speech_voices.dart';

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
    // Never use a partial list. A duplicate could be outside the prefix.
    if (array.length > 4096) return const [];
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

  bool? _boolProp(JSObject obj, String name) {
    final raw = obj.getProperty<JSAny?>(name.toJS);
    if (raw == null || !raw.isA<JSBoolean>()) return null;
    return (raw as JSBoolean).toDart;
  }

  WebVoiceInfo _info(JSObject voice) => WebVoiceInfo(
    uri: _stringProp(voice, 'voiceURI'),
    name: _stringProp(voice, 'name'),
    tag: _stringProp(voice, 'lang'),
    localService: _boolProp(voice, 'localService'),
    preferred: _boolProp(voice, 'default') == true,
  );

  WebSpeechVoices _catalog(List<JSObject> raw) =>
      WebSpeechVoices(raw.map(_info).toList(growable: false));

  @override
  Future<WebSpeechVoices> listVoices() async {
    final synth = _synth;
    if (synth == null) return WebSpeechVoices(const []);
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
    return _catalog(raw);
  }

  @override
  void speak({
    required String text,
    required double rate,
    required double pitch,
    required DeviceVoice voice,
    required void Function() onStart,
    required void Function() onEnd,
    required void Function(String error) onError,
  }) {
    try {
      final synth = _synth;
      final ctor = _utteranceCtor;
      if (synth == null || ctor == null) {
        onError('speech.unavailable');
        return;
      }
      _cancel(synth);

      // Get a fresh object for every utterance, including seek and resume.
      // No await or text handoff between checking identity and calling speak.
      final raw = _rawVoices(synth);
      final index = _catalog(raw).indexOf(voice);
      if (index == null) {
        onError(webVoiceUnavailable);
        return;
      }
      final selected = raw[index];
      final utterance = ctor.callAsConstructor<JSObject>(''.toJS);
      utterance.setProperty('rate'.toJS, rate.toJS);
      utterance.setProperty('pitch'.toJS, pitch.toJS);
      final lang = _stringProp(selected, 'lang');
      if (lang.isNotEmpty) utterance.setProperty('lang'.toJS, lang.toJS);
      utterance.setProperty('voice'.toJS, selected);
      final applied = utterance.getProperty<JSAny?>('voice'.toJS);
      if (!identical(applied, selected) || !_info(selected).matches(voice)) {
        onError(webVoiceUnavailable);
        return;
      }
      utterance.setProperty('onstart'.toJS, ((JSAny? _) => onStart()).toJS);
      utterance.setProperty(
        'onend'.toJS,
        ((JSAny? _) {
          if (!identical(_activeUtterance, utterance)) return;
          _activeUtterance = null;
          onEnd();
        }).toJS,
      );
      utterance.setProperty(
        'onerror'.toJS,
        ((JSAny? _) {
          if (!identical(_activeUtterance, utterance)) return;
          _activeUtterance = null;
          onError('speech.unavailable');
        }).toJS,
      );
      utterance.setProperty('text'.toJS, text.toJS);
      _activeUtterance = utterance;
      synth.callMethod<JSAny?>('speak'.toJS, utterance);
    } catch (_) {
      _activeUtterance = null;
      onError('speech.unavailable');
    }
  }

  void _cancel(JSObject synth) {
    _activeUtterance = null;
    if (_boolProp(synth, 'speaking') == true ||
        _boolProp(synth, 'pending') == true) {
      synth.callMethod<JSAny?>('cancel'.toJS);
    }
  }

  @override
  void cancel() {
    try {
      final synth = _synth;
      if (synth != null) _cancel(synth);
    } catch (_) {
      // Ignore late callbacks even if the browser has removed its speech API.
      _activeUtterance = null;
    }
  }
}
