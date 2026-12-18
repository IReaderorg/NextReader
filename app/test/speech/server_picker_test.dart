import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/speech/data/platform_speech.dart';
import 'package:nextreader/features/speech/domain/server_session.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/server_picker.dart';

import 'package:nextreader/features/speech/presentation/speech_sheet.dart';

import 'playback_test.dart' show TestSpeech;

class _Playback extends TestSpeech {
  _Playback(Stream<SpeechState> events) : super(stream: events);
  SpeechServer? destination;
  @override
  Future<void> play(Narration chapter, {int? offset}) async {
    destination = chapter.server;
    await super.play(chapter, offset: offset);
  }
}

class _Fake implements SpeechSynthesis {
  final calls = <String>[];
  @override
  Future<Uint8List> render(SpeechServer server, String passage) async {
    calls.add(passage);
    return Uint8List(42);
  }

  @override
  void cancel() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Full player waits for consent and binds it to this Play only', (
    tester,
  ) async {
    final events = StreamController<SpeechState>.broadcast(sync: true);
    addTearDown(events.close);
    const first = Narration(title: 'Read', text: 'Local prose', bookId: 3);
    final provider = SpeechServer.gradio(
      'https://reader.example.org',
      name: 'say',
    );
    final playback = _Playback(events.stream);
    await tester.pumpWidget(
      MaterialApp(
        home: SpeechSheet(
          chapter: first,
          repository: playback,
          serversEnabled: true,
          activeServer: provider,
        ),
      ),
    );
    events.add(const SpeechState());
    await tester.pumpAndSettle();
    for (final approve in [false, true]) {
      await tester.tap(find.byTooltip('Play'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(find.textContaining('https://reader.example.org'), findsOneWidget);
      expect(playback.starts, 0);
      await tester.tap(find.text(approve ? 'Play' : 'Cancel').last);
      await tester.pumpAndSettle();
      expect(playback.starts, approve ? 1 : 0);
    }
    expect(playback.destination, same(provider));
    events.add(SpeechState(chapterId: first.id, phase: SpeechPhase.speaking));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(playback.actions, [SpeechAction.pause]);
    expect(find.textContaining('https://reader.example.org'), findsNothing);
  });
  test('Only a consented play obtains renderer requests, never titles or endpoints', () async {
    const chapter = Narration(
      title: 'Secret title',
      text: 'A book. More text.',
    );
    const channel = MethodChannel('dev.nextreader.app/speech');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      channel.setMethodCallHandler(null);
    });
    final device = _Fake();
    final speech = PlatformSpeech(servers: ServerSession(device));
    final server = SpeechServer.coqui('https://example.org');
    await speech.play(chapter.using(server));
    final args = calls.single.arguments as Map;
    final token = args['renderer'];
    expect(token, hasLength(32));
    expect(args.toString(), isNot(contains('example.org')));
    Future<Object?> render() async {
      final data = channel.codec.encodeMethodCall(
        MethodCall('synthesize', {
          'id': chapter.id,
          'request': '1',
          'renderer': token,
          'start': 2,
          'length': 5,
        }),
      );
      final response = Completer<Object?>();
      await messenger.handlePlatformMessage(channel.name, data, (result) {
        response.complete(channel.codec.decodeEnvelope(result!));
      });
      return response.future;
    }

    expect(device.calls, isEmpty);
    expect(await render(), hasLength(42));
    expect(device.calls, ['book.']);
    await speech.play(chapter);
    expect(calls.last.arguments, isNot(contains('renderer')));
    expect(await render(), isNull);
    expect(device.calls, ['book.']);
  });

  testWidgets('Address validation and an explicit per-session consent prompt', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 590);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SpeechServer? selected;
    bool approved = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () => showServerPicker(
                    context,
                    current: selected,
                    onChanged: (v) => selected = v,
                  ),
                  child: const Text('Configure'),
                ),
                TextButton(
                  onPressed: () async {
                    approved = await confirmSynthesis(context, selected!);
                  },
                  child: const Text('Authorize'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Configure'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Coqui'));
    await tester.pumpAndSettle();
    final url = find.byKey(const ValueKey('speech-address'));
    await tester.enterText(url, 'http://example.org');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(selected, isNull);
    expect(find.textContaining('HTTPS'), findsWidgets);
    await tester.enterText(url, 'https://example.org');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(selected?.service.host, 'example.org');
    await tester.tap(find.text('Authorize'));
    await tester.pumpAndSettle();
    expect(find.textContaining('https://example.org'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(approved, isFalse);
    await tester.tap(find.text('Authorize'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play'));
    await tester.pumpAndSettle();
    expect(approved, isTrue);
    expect(tester.takeException(), isNull);
  });
}
