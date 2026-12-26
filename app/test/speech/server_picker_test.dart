import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/chapter_body.dart';
import 'package:nextreader/features/speech/data/platform_speech.dart';
import 'package:nextreader/features/speech/domain/server_session.dart';
import 'package:nextreader/features/speech/domain/speech_server.dart';
import 'package:nextreader/features/speech/domain/speech.dart';
import 'package:nextreader/features/speech/presentation/server_picker.dart';
import 'package:nextreader/features/speech/presentation/speech_sheet.dart';
import 'package:nextreader/features/speech/speech_services.dart';
import 'package:nextreader/preview.dart';
import 'package:nextreader/settings.dart';

import 'playback_test.dart' show TestSpeech;
import 'sheet_test.dart' show expandedTransport;
import 'speech_fixture.dart';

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

List<String> _idleDevice() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockStreamHandler(
    const EventChannel('dev.nextreader.app/speech/state'),
    MockStreamHandler.inline(
      onListen: (_, sink) => sink.success({'phase': 'idle'}),
    ),
  );
  final commands = <String>[];
  messenger.setMockMethodCallHandler(
    const MethodChannel('dev.nextreader.app/speech'),
    (call) async {
      commands.add(call.method);
      return null;
    },
  );
  return commands;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'a saved profile is selected when opening the player but never auto-starts',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const profile = AudioEngineProfile(
        id: 'piper',
        name: 'Local',
        server: SpeechServer(
          kind: ServerKind.piper,
          address: 'http://127.0.0.1:5000/',
        ),
      );
      final oldStore = testAudioStudioStore;
      testAudioStudioStore = SpeechProfileFixture(
        const SpeechProfiles(items: [profile], revision: 3, activeId: 'piper'),
      );
      addTearDown(() => testAudioStudioStore = oldStore);
      final commands = _idleDevice();
      final library = PreviewLibrary(empty: true);
      final book = await library.saveBook('A trip', 'Ada', [
        (title: 'First', text: 'By sea.'),
      ]);
      final part = await library.read(book.id, 0);
      final chapters = await library.contents(book.id);
      final preferences = ReadingPreferences(null);
      addTearDown(preferences.dispose);
      await tester.pumpWidget(
        ReadingScope(
          preferences: preferences,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showListeningPlayer(
                    context,
                    book: book,
                    library: library,
                    chapters: chapters,
                    index: 0,
                    original: part,
                    displayed: part,
                    translated: null,
                    showOriginal: true,
                    settings: preferences,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SpeechSheet>(find.byType(SpeechSheet)).activeServer,
        same(profile.server),
      );
      expect(commands, isEmpty);
      await tester.tap(expandedTransport('Play'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 320));
      expect(find.text(profile.server.address), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(commands, isEmpty);
      expect(speechServers.active, isNull);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    },
  );

  for (final failed in [false, true]) {
    testWidgets(
      'a late profile load cannot reopen the reader after Back (failed: $failed)',
      (tester) async {
        final result = Completer<SpeechProfiles>();
        final oldStore = testAudioStudioStore;
        var loads = 0;
        testAudioStudioStore = SpeechProfileFixture()
          ..onLoad = () {
            loads++;
            return result.future;
          };
        addTearDown(() => testAudioStudioStore = oldStore);
        final commands = _idleDevice();
        final library = PreviewLibrary(empty: true);
        final book = await library.saveBook('A trip', 'Ada', [
          (title: 'First', text: 'By sea.'),
        ]);
        final part = await library.read(book.id, 0);
        final chapters = await library.contents(book.id);
        final settings = ReadingPreferences(null);
        addTearDown(settings.dispose);
        await tester.pumpWidget(
          ReadingScope(
            preferences: settings,
            child: const MaterialApp(home: Scaffold()),
          ),
        );
        final navigator = Navigator.of(tester.element(find.byType(Scaffold)));
        const reader = Key('reader');
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(builder: (_) => const Scaffold(key: reader)),
          ),
        );
        await tester.pumpAndSettle();
        final caller = tester.element(find.byKey(reader));
        unawaited(
          showListeningPlayer(
            caller,
            book: book,
            library: library,
            chapters: chapters,
            index: 0,
            original: part,
            displayed: part,
            translated: null,
            showOriginal: true,
            settings: settings,
          ),
        );
        await tester.pumpAndSettle();
        expect(loads, 1);
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(caller.mounted, isTrue);
        if (failed) {
          result.completeError(
            const SynthesisFailure('load', 'private', SpeechIssue.storage),
          );
        } else {
          result.complete(const SpeechProfiles(items: [], revision: 1));
        }
        await tester.pumpAndSettle();
        expect(find.byType(SpeechSheet), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);
        expect(navigator.canPop(), isFalse);
        expect(commands, isEmpty);
      },
    );
  }

  testWidgets('Full player waits for consent and binds it to this Play only', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final events = StreamController<SpeechState>.broadcast(sync: true);
    addTearDown(events.close);
    const first = Narration(title: 'Read', text: 'Local prose', bookId: 3);
    const provider = SpeechServer(
      kind: ServerKind.gradio,
      address: 'https://reader.example.org/gradio_api/call/say',
      apiName: 'say',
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
      await tester.tap(expandedTransport('Play'));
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
    await tester.tap(expandedTransport('Pause'));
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
    const server = SpeechServer(
      kind: ServerKind.coqui,
      address: 'https://example.org/api/tts',
    );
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
    final oldProbe = testSpeechProbe;
    addTearDown(() => testSpeechProbe = oldProbe);
    final fixture = SpeechProbeFixture()
      ..onValidate = (draft) async {
        if (draft.address == 'http://example.org') {
          throw const SynthesisFailure(
            'validate',
            'private address',
            SpeechIssue.endpoint,
          );
        }
        return const SpeechServer(
          kind: ServerKind.coqui,
          address: 'https://example.org/api/tts',
        );
      };
    testSpeechProbe = () => fixture;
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
    expect(selected?.address, 'https://example.org/api/tts');
    expect(fixture.drafts.map((server) => server.address), [
      'http://example.org',
      'https://example.org',
    ]);
    expect(fixture.calls, isEmpty);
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
