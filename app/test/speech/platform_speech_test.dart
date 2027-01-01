import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnira/features/speech/data/platform_speech.dart';
import 'package:omnira/features/speech/domain/speech.dart';

import 'narration_identity_test.dart' show repeatedBook;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'only an interrupted play request maps a paused native tick to Pause',
    () {
      const target = Narration(title: 'One', text: 'Read.');
      SpeechAction action(Object? pending, {String phase = 'paused'}) =>
          PlatformSpeech.decode({
            'id': target.id,
            'phase': phase,
            'resumeOnFocus': pending,
          }).actionFor(target);
      expect(action(true), SpeechAction.pause);
      expect(action(false), SpeechAction.resume);
      expect(action(null), SpeechAction.resume);
      expect(action('true'), SpeechAction.resume);
      expect(action(true, phase: 'idle'), SpeechAction.start);
    },
  );

  const channel = MethodChannel('dev.omnira.app/speech');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('catalog reads and engine choices never send a chapter', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method != 'voiceCatalog') return null;
      return {
        'engines': {'reader': 'Reader', 12: false},
        'engine': 'reader',
        'canInstall': true,
        'voices': [
          {
            'id': 'one',
            'name': 'Mira',
            'language': 'English',
            'tag': 'en-US',
            'online': true,
            'installed': true,
          },
          {
            'id': 'two',
            'language': 'Persian',
            'tag': 'fa-IR',
            'online': false,
            'installed': false,
          },
          {'id': 'unknown', 'tag': 'xx'},
        ],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final speech = PlatformSpeech();
    final catalog = await speech.voiceCatalog('reader');
    expect(catalog.engine, 'reader');
    expect(catalog.engines, {'reader': 'Reader'});
    expect(catalog.canInstall, isTrue);
    expect(catalog.voices, hasLength(2));
    expect(catalog.filtered(query: 'mir').single.label, 'Mira');
    expect(catalog.voices[1].installed, isFalse);
    expect(catalog.filtered(tag: 'fa-IR').single.id, 'two');
    expect(catalog.filtered(query: 'ENGL').single.id, 'one');
    expect(catalog.filtered(offlineOnly: true).single.id, 'two');
    await speech.chooseVoice(catalog.engine, catalog.voices.first);
    await speech.installVoices(catalog.engine);
    expect(calls.map((c) => c.method), [
      'voiceCatalog',
      'configure',
      'installVoices',
    ]);
    expect(calls.first.arguments, {'engine': 'reader'});
    expect(calls[1].arguments, {
      'engine': 'reader',
      'voice': 'one',
      'online': true,
    });
    expect(calls.last.arguments, {'engine': 'reader'});
  });

  test(
    'adapter sends each chapter once and issues compact follow-up commands',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const chapter = Narration(title: 'River', text: 'A gentle current');
      final service = PlatformSpeech();
      await service.play(chapter);
      await service.command(SpeechAction.pause);
      await service.configure(rate: 1.25, pitch: .9, minutes: 15);
      expect(calls.map((call) => call.method), ['start', 'pause', 'configure']);
      expect(calls[0].arguments, {
        'id': chapter.id,
        'title': chapter.title,
        'text': chapter.text,
      });
      expect(calls[1].arguments, isNull);
      expect(calls[2].arguments, {'rate': 1.25, 'pitch': .9, 'minutes': 15});
      await service.enqueue('before', chapter);
      await service.enqueue(chapter.id, null);
      expect(calls[3].method, 'enqueue');
      expect(calls[3].arguments, {
        'afterId': 'before',
        'id': chapter.id,
        'title': chapter.title,
        'text': chapter.text,
      });
      expect(calls[4].arguments, {'afterId': chapter.id});
      expect(await service.switchChapter('before', chapter), isFalse);
      expect(calls[5].method, 'switchChapter');
      expect(calls[5].arguments, calls[3].arguments);
      await service.play(chapter, offset: 5);
      expect(calls[6].arguments, {
        'id': chapter.id,
        'title': chapter.title,
        'text': chapter.text,
        'offset': 5,
      });
      expect(await service.seekTo(chapter.id, 8), isFalse);
      expect(calls[7].method, 'seekTo');
      expect(calls[7].arguments, {'id': chapter.id, 'offset': 8});
    },
  );

  test('duplicate chapters carry only opaque book and slot keys', () async {
    final sent = <Map<Object?, Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      sent.add(call.arguments as Map<Object?, Object?>);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = PlatformSpeech();
    final first = repeatedBook().opened;
    final second = repeatedBook(index: 1).opened;
    final private = repeatedBook(remember: false).opened;
    await service.play(first);
    await service.enqueue(first.id, second);
    await service.play(private);
    expect(
      sent.first.keys,
      unorderedEquals([
        'title',
        'text',
        'id',
        'bookTitle',
        'chapterTitle',
        'bookId',
        'chapterIndex',
        'book',
        'slot',
      ]),
    );
    expect(sent.first['slot'], matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(sent[1]['slot'], isNot(sent.first['slot']));
    expect(
      sent[1].keys,
      unorderedEquals([
        'title',
        'text',
        'id',
        'bookTitle',
        'chapterTitle',
        'bookId',
        'chapterIndex',
        'book',
        'slot',
        'afterId',
      ]),
    );
    expect(
      sent.last.keys,
      unorderedEquals(['title', 'text', 'id', 'remember']),
    );
    expect(sent.first['book'], sent[1]['book']);
    expect(sent.last['remember'], isFalse);
    expect(sent[1]['afterId'], sent.first['id']);
    expect(sent.map((map) => map['id']).toSet(), hasLength(3));
    for (final fields in sent) {
      expect(fields['id'], matches(RegExp(r'^[0-9:]{1,128}$')));
    }
  });

  test(
    'platform resume scopes separate books without retaining private playback',
    () async {
      final sent = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        sent.add(call.arguments as Map<Object?, Object?>);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final service = PlatformSpeech();
      const first = Narration(title: 'First', text: 'A.', bookId: 12);
      const second = Narration(title: 'Second', text: 'B.', bookId: 12);
      const other = Narration(title: 'First', text: 'A.', bookId: 13);
      const private = Narration(
        title: 'First',
        text: 'A.',
        bookId: 12,
        remember: false,
      );
      await service.play(first);
      await service.enqueue(first.id, second);
      await service.switchChapter(first.id, other);
      await service.play(private);
      expect(sent[0]['book'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(sent[0]['book'], sent[1]['book']);
      expect(sent[0]['book'], isNot(sent[2]['book']));
      expect(sent.last['remember'], isFalse);
      expect(sent.last.containsKey('book'), isFalse);
    },
  );

  test('private and unscoped playback skip older positions', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'hasPreviousPosition' ? true : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final service = PlatformSpeech();
    final current = repeatedBook().opened;
    for (final voice in [
      repeatedBook(remember: false).opened,
      const Narration(title: 'Old', text: 'Day', bookId: 12),
    ]) {
      expect(await service.hasPreviousPosition(voice), isFalse);
      expect(await service.previousPosition(voice), isNull);
    }
    expect(calls, isEmpty);
    await service.play(current);
    await service.switchChapter(current.id, repeatedBook(index: 1).opened);
    expect(calls.map((call) => call.method), ['start', 'switchChapter']);
    expect(await service.hasPreviousPosition(current), isTrue);
    final lookup = calls.last.arguments as Map;
    expect(lookup.keys, ['book']);
    expect(lookup['book'], (calls.first.arguments as Map)['book']);
    expect(await service.previousPosition(current), isNull);
    expect(calls.last.method, 'previousPosition');
    expect((calls.last.arguments as Map).containsKey('renderer'), isFalse);
  });

  test('native events preserve progress and reject unknown status values', () {
    final state = PlatformSpeech.decode({
      'phase': 'speaking',
      'id': '1',
      'hasPosition': true,
      'progress': 1.2,
      'offset': 12,
      'remainingMs': 62500,
      'rate': 1.25,
      'pitch': .9,
      'minutes': 15,
      'voices': {'custom.en': 'English'},
      'voice': 'custom.en',
    });
    expect(state.phase, SpeechPhase.speaking);
    expect(state.hasPosition, isTrue);
    expect(state.progress, 1);
    expect(state.offset, 12);
    expect(
      state.sleepDeadline!.difference(DateTime.now()).inSeconds,
      inInclusiveRange(61, 62),
    );
    expect(state.rate, 1.25);
    expect(state.pitch, .9);
    expect(state.minutes, 15);
    expect(state.voices['custom.en'], 'English');
    expect(state.voice, 'custom.en');
    expect(
      PlatformSpeech.decode({'phase': 'unknown'}).phase,
      SpeechPhase.failed,
    );
  });

  test(
    'notification metadata and cover bytes are sent only when remember is true',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final service = PlatformSpeech();
      final cover = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
      final publicChapter = Narration(
        title: 'Dune · Arrakis',
        bookTitle: 'Dune',
        chapterTitle: 'Arrakis',
        cover: cover,
        text: 'First paragraph.\nSecond paragraph.',
      );
      final privateChapter = Narration(
        title: 'Dune · Arrakis',
        bookTitle: 'Dune',
        chapterTitle: 'Arrakis',
        cover: cover,
        text: 'First paragraph.\nSecond paragraph.',
        remember: false,
      );
      await service.play(publicChapter);
      await service.play(privateChapter);
      final firstArgs = calls[0].arguments as Map;
      expect(firstArgs['bookTitle'], 'Dune');
      expect(firstArgs['chapterTitle'], 'Arrakis');
      expect(firstArgs['cover'], cover);
      final secondArgs = calls[1].arguments as Map;
      expect(secondArgs['remember'], isFalse);
      expect(secondArgs.containsKey('bookTitle'), isFalse);
      expect(secondArgs.containsKey('chapterTitle'), isFalse);
      expect(secondArgs.containsKey('cover'), isFalse);
    },
  );
}
