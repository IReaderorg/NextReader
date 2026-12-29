@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/video/presentation/video_document.dart';

@JS('document.createElement')
external _Frame _createElement(String name);

@JS('document.body.appendChild')
external void _append(JSObject element);

@JS('window.addEventListener')
external void _listen(String type, JSFunction callback);

@JS('window.removeEventListener')
external void _unlisten(String type, JSFunction callback);

extension type _Frame._(JSObject _) implements JSObject {
  external void setAttribute(String name, String value);
  external set srcdoc(String value);
  external _Window? get contentWindow;
  external void remove();
}

extension type _Window._(JSObject _) implements JSObject {
  external void postMessage(String data, String destination);
}

extension type _Event._(JSObject _) implements JSObject {
  external JSObject? get source;
  external JSAny? get data;
}

void main() {
  testWidgets(
    'HLS on demand stays within the selected ticket even when native support is advertised',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      // Flutter's browser test server serves package files directly. It
      // doesn't mount the release asset bundle. Use the same decoder bytes.
      final library = await tester.runAsync(() async {
        final uri = Uri.base.resolve('/packages/omnira/third_party/hls.min.js');
        final response = await http
            .get(uri)
            .timeout(const Duration(seconds: 15));
        expect(response.statusCode, 200);
        return utf8.decode(response.bodyBytes);
      });
      final html = playerDocument(
        tester.element(find.byType(Scaffold)),
        'http://127.0.0.1:1234/${'a' * 64}',
        format: 'hls',
        hlsLibrary: library!,
      );
      final result = await tester.runAsync(
        () => _probe(
          html
              .replaceAll('http://127.0.0.1:*', '')
              .replaceFirst(
                '</script>',
                '</script><script>$_hlsProbe</script>',
              ),
          'hls:',
        ),
      );
      expect(result, [
        'hls:manifest',
        'hls:rendition',
        'hls:identity',
        'hls:segment',
        'hls:blocked',
        'hls:blocked',
        'hls:blocked',
        'hls:blocked',
        'hls:attached',
      ]);
    },
  );

  testWidgets('a redirect retry keeps the stream, position and play intent', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final html = playerDocument(
      tester.element(find.byType(Scaffold)),
      'http://127.0.0.1:1234/${'a' * 64}',
      resumeMs: 12500,
    );
    final reply = await tester.runAsync(
      () => _probe(
        html
            .replaceAll('http://127.0.0.1:*', '')
            .replaceFirst('<script>', '<script>$_fakeDecoder</script><script>')
            .replaceFirst('</body>', '<script>$_redirectProbe</script></body>'),
        'omnira.status:',
      ),
    );
    expect(reply, [
      'omnira.status:0',
      'omnira.status:resumed',
      'omnira.status:0',
      'omnira.status:paused',
    ]);
  });

  testWidgets(
    'only a backup for the failed sequence can take over a rollback',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final html = playerDocument(
        tester.element(find.byType(Scaffold)),
        'http://127.0.0.1:1234/${'a' * 64}',
        resumeMs: 12500,
      );
      final reply = await tester.runAsync(
        () => _probe(
          html
              .replaceAll('http://127.0.0.1:*', '')
              .replaceFirst(
                '<script>',
                '<script>$_fakeDecoder</script><script>',
              )
              .replaceFirst(
                '</body>',
                '<script>$_fallbackProbe</script></body>',
              ),
          'omnira.status:',
        ),
      );
      expect(reply, [
        'omnira.status:0',
        'omnira.status:-1',
        'omnira.status:-2',
        'omnira.status:-3',
        'omnira.status:4',
        'omnira.status:-5',
        'omnira.status:paused',
      ]);
    },
  );

  testWidgets(
    'automatic subtitle selection uses embedded language before the display label',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final html = playerDocument(tester.element(find.byType(Scaffold)), null)
          .replaceFirst('</body>', '''<script>
          document.getElementById('video').addTextTrack('subtitles', 'SDH', 'es-MX');
        </script></body>''');
      Future<List<String>?> names(int slot) => tester.runAsync(
        () => _probe(
          html,
          'omnira.text:1:',
          request: jsonEncode({
            'action': 'embedded',
            'value': {'id': 1, 'slot': slot, 'item': 0, 'sequence': 0},
          }),
        ),
      );
      expect(await names(-1), ['omnira.text:1:["SDH"]']);
      expect(await names(-3), ['omnira.text:1:["es-MX"]']);
    },
  );

  testWidgets('sandboxed personal player answers a timing request', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final html = playerDocument(tester.element(find.byType(Scaffold)), null);
    Future<List<String>?> timing(int item, int sequence) => tester.runAsync(
      () => _probe(
        html,
        'omnira.text:1:',
        request: jsonEncode({
          'action': 'embedded',
          'value': {'id': 1, 'slot': -2, 'item': item, 'sequence': sequence},
        }),
      ),
    );
    expect(await timing(1, 0), ['omnira.text:1:invalid']);
    expect(await timing(0, 1), ['omnira.text:1:invalid']);
    expect(await timing(0, 0), ['omnira.text:1:[0,0]']);
  });

  testWidgets('a seek settling in a hidden document stays paused on return', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final html = playerDocument(tester.element(find.byType(Scaffold)), null);
    final reply = await tester.runAsync(
      () => _probe(
        html.replaceFirst(
          '</body>',
          '<script>$_hiddenSeekProbe</script></body>',
        ),
        'seek:',
        timeout: const Duration(seconds: 15),
      ),
    );
    expect(reply, ['seek:hidden', 'seek:returned']);
  });

  testWidgets('a late repeat loops at EOF unless playback was interrupted', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final html = playerDocument(tester.element(find.byType(Scaffold)), null);
    final reply = await tester.runAsync(
      () => _probe(
        html.replaceFirst('</body>', '<script>$_repeatProbe</script></body>'),
        'loop:',
        timeout: const Duration(seconds: 15),
      ),
    );
    expect(reply, [
      'loop:playing',
      'loop:paused',
      'loop:sleep',
      'loop:stopped',
    ]);
  });
}

// Flutter's test binding does not composite HTML platform views. Run
// the real decoder in an isolated frame, with the same sandbox policy.
Future<List<String>> _probe(
  String html,
  String prefix, {
  String? request,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final result = Completer<List<String>>();
  final frame = _createElement('iframe')
    ..setAttribute('sandbox', 'allow-scripts')
    ..setAttribute('referrerpolicy', 'no-referrer')
    ..srcdoc = html;
  final received = <String>[];
  void message(_Event event) {
    final sender = frame.contentWindow;
    final data = event.data;
    if (result.isCompleted ||
        sender == null ||
        !sender.strictEquals(event.source).toDart ||
        data == null ||
        !data.isA<JSString>()) {
      return;
    }
    final text = (data as JSString).toDart;
    if (text == 'omnira.ready' && request != null) {
      sender.postMessage(request, '*');
    } else if (text == '${prefix}end') {
      result.complete(received);
    } else if (text.startsWith(prefix)) {
      received.add(text);
      // Rejected requests have one terminal reply and no trailing end marker.
      if (text == '${prefix}invalid') result.complete(received);
    }
  }

  final listener = message.toJS;
  _listen('message', listener);
  try {
    _append(frame);
    return await result.future.timeout(timeout);
  } finally {
    _unlisten('message', listener);
    frame.remove();
  }
}

// Use the packaged decoder and its real loader contract, stopping at the
// network boundary. No loopback or provider requests leave this test.
const _hlsProbe = r'''
const media = document.getElementById('video');
media.canPlayType = () => 'maybe';
Hls.isSupported = () => true;
const report = result => parent.postMessage('hls:' + result, '*');
const ticket = document.body.dataset.stream;
const own = ticket + '/r/' + 'c'.repeat(64);
const resources = new Map([
  [ticket + '/video.m3u8', 'manifest'],
  [own + '.m3u8', 'rendition'], [own + '.bin', 'identity'], [own + '.ts', 'segment']
]);
Hls.DefaultConfig.loader.prototype.load = context =>
  report(resources.get(context.url) || 'leaked');
Hls.prototype.loadSource = function(url) {
  const load = value => new this.config.loader(this.config).load({url:value}, {}, {
    onError(error) { report(error.code === 403 ? 'blocked' : 'unexpected'); }
  });
  load(url);
  for (const path of ['.m3u8','.bin','.ts']) load(own + path);
  load('https://unrelated.example/test.ts');
  load(own.replace(ticket, ticket.replace('1234','4321')) + '.ts');
  load(own + '.bin?other');
  load(own + '.ts/../other');
};
Hls.prototype.attachMedia = function(video) {
  report(video === media ? 'attached' : 'wrong');
  report('end');
};
''';

// Intercept the synthetic element before src is assigned. The frame's CSP
// also has no loopback permission. Only the decoder commands are real.
const _fakeDecoder = r'''
const fake = {src:'', loads:0, plays:0, at:0, state:0, error:null};
const element = document.getElementById('video');
Object.defineProperties(element, {
  src:{set(value) {fake.src = value;}},
  currentSrc:{get() {return fake.src;}},
  readyState:{get() {return fake.state;}},
  currentTime:{get() {return fake.at;}, set(value) {fake.at = value;}},
  duration:{value:90},
  error:{get() {return fake.error;}},
  load:{value() {fake.loads++; fake.error = null; fake.at = 0; fake.state = 0;}},
  play:{value() {fake.plays++; return Promise.resolve();}},
  pause:{value() {}}
});
''';

const _redirectProbe = r'''
try {
  const send = (action, value) => window.omniraMedia({action, value});
  const fail = () => {
    fake.error = {};
    element.dispatchEvent(new Event('error'));
  };
  const metadata = () => {
    fake.state = element.HAVE_METADATA;
    element.dispatchEvent(new Event('loadedmetadata'));
  };
  const stream = fake.src;
  fail();
  // The initial error can precede the platform handoff. Repeated view
  // updates and another error for this load must not cause a second offer.
  send('view', {active:true, onStage:true});
  send('view', {active:true, onStage:true});
  fail();
  send('retryRedirect', 3);
  if (!stream || fake.loads !== 1) throw Error();
  send('retryRedirect', 0);
  send('retryRedirect', 0);
  // An event from the failed load must not consume the pending resume.
  element.dispatchEvent(new Event('loadedmetadata'));
  if (fake.at !== 0 || fake.plays !== 0) throw Error();
  metadata();
  if (fake.src !== stream || fake.loads !== 2 || fake.plays !== 1 ||
      fake.at !== 12.5) throw Error();
  parent.postMessage('omnira.status:resumed', '*');
  send('pause');
  fail();
  send('retryRedirect', 0);
  metadata();
  if (fake.src !== stream || fake.loads !== 3 || fake.plays !== 1 ||
      fake.at !== 12.5) throw Error();
  parent.postMessage('omnira.status:paused', '*');
} catch (_) {
  parent.postMessage('omnira.status:failed', '*');
} finally {
  parent.postMessage('omnira.status:end', '*');
}
''';

const _fallbackProbe = r'''
try {
  const send = (action, value) => window.omniraMedia({action, value});
  const ticket = key => document.body.dataset.stream.slice(0, -64) + key.repeat(64);
  const change = (sequence, key, previous, fallback = true) => send('quality', {
    sequence, ticket:ticket(key), previous, fallback, seekable:true
  });
  const fail = () => {
    fake.error = {};
    element.dispatchEvent(new Event('error'));
  };
  send('view', {active:true, onStage:true});
  fail();
  change(1, 'b', 0);
  if (fake.src !== ticket('b') + '/video') throw Error();
  fail();
  // No metadata from the restoring original has arrived. A stale automatic
  // choice or a manual change must not claim its pending position.
  change(2, 'c', 1);
  change(3, 'c', 0, false);
  if (fake.src !== ticket('a') + '/video') throw Error();
  send('pause');
  change(4, 'd', 0);
  send('cancelQuality', 1);
  element.dispatchEvent(new Event('loadedmetadata'));
  if (fake.at !== 0 || fake.plays !== 0) throw Error();
  fake.state = element.HAVE_METADATA;
  element.dispatchEvent(new Event('loadedmetadata'));
  fake.state = element.HAVE_CURRENT_DATA;
  element.dispatchEvent(new Event('loadeddata'));
  send('commitQuality', 4);
  change(5, 'c', 0);
  if (fake.src !== ticket('d') + '/video' || fake.at !== 12.5 || fake.plays !== 0) throw Error();
  parent.postMessage('omnira.status:paused', '*');
} catch (_) {
  parent.postMessage('omnira.status:failed', '*');
} finally {
  parent.postMessage('omnira.status:end', '*');
}
''';

const _wavSetup = r'''
  const by = id => document.getElementById(id);
  const video = by('video'), input = by('input'), mark = by('markPoint');
  const once = name => new Promise(resolve =>
    video.addEventListener(name, resolve, {once:true}));
  // A 1.5 s silent PCM WAV, mono at 8 kHz, picked entirely inside the frame.
  const pcm = new Uint8Array(44 + 12000).fill(128, 44);
  pcm.set(Uint8Array.from(atob('UklGRgQvAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YeAuAAA='), c => c.charCodeAt(0)));
  const pick = new DataTransfer();
  pick.items.add(new File([pcm], 'silence.wav', {type:'audio/wav'}));
  input.onclick = event => event.preventDefault();
  video.muted = true;
  const loaded = once('canplay');
  by('open').click();
  input.files = pick.files;
  input.dispatchEvent(new Event('change'));
  await loaded;
''';

const _hiddenSeekProbe =
    '(async () => {$_wavSetup'
    r'''
  // Only visibility is synthetic. Let the real media element deliver seeked.
  const visibility = hidden => {
    Object.defineProperty(document, 'hidden', {configurable:true, value:hidden});
    document.dispatchEvent(new Event('visibilitychange'));
  };
  await video.play();
  const landed = once('seeked');
  window.omniraMedia({action:'seek', value:850});
  if (!video.seeking || video.paused) throw Error('seek did not start in playback');
  visibility(true);
  await landed;
  if (!video.paused || Math.abs(video.currentTime - .85) > .1) {
    throw Error('interrupted seek did not settle paused');
  }
  parent.postMessage('seek:hidden', '*');
  visibility(false);
  if (!video.paused) throw Error('return resumed playback');
  const moved = once('seeked');
  window.omniraMedia({action:'seek', value:250});
  await moved;
  if (!video.paused || Math.abs(video.currentTime - .25) > .1) {
    throw Error('new position lost on return');
  }
  parent.postMessage('seek:returned', '*');
})().catch(error => parent.postMessage('seek:' + error.message, '*'))
    .finally(() => parent.postMessage('seek:end', '*'));
''';

const _repeatProbe =
    '(async () => {$_wavSetup'
    r'''
  const seek = async at => {
    const ready = once('seeked');
    video.currentTime = at;
    await ready;
  };
  // Reproduce a delayed timeupdate. The decoder must reach EOF before
  // the repeat handler runs. Deliver competing commands at that same edge.
  let interrupt;
  video.addEventListener('timeupdate', event => {
    if (!video.ended) event.stopImmediatePropagation();
    else if (interrupt) window.omniraMedia(interrupt);
  }, true);
  for (const [mode, command] of [
    ['playing', null],
    ['paused', {action:'pause'}],
    ['sleep', {action:'sleep', value:[1,1]}],
    ['stopped', {action:'view', value:{active:false,onStage:false}}],
  ]) {
    interrupt = null;
    video.pause();
    if (mark.hidden) by('clearRepeat').click();
    await seek(.1);
    mark.click();
    await seek(1.499);
    const armed = once('seeked');
    mark.click();
    if (!mark.hidden) throw Error('repeat was not set');
    await armed;
    interrupt = command;
    const finished = once(command ? 'ended' : 'seeked');
    video.playbackRate = 2;
    await video.play();
    await finished;
    if (command ? (!video.paused || !video.ended) :
        (video.paused || !mark.hidden || Math.abs(video.currentTime - .1) > .25)) {
      throw Error('unexpected state at ' + mode);
    }
    parent.postMessage('loop:' + mode, '*');
  }
})().catch(error => parent.postMessage('loop:' + error.message, '*'))
    .finally(() => parent.postMessage('loop:end', '*'));
''';
