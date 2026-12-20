import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/bridge/native_library.dart';
import 'package:nextreader/features/library/domain/library.dart';
import 'package:nextreader/features/translation/data/settings_store.dart';
import 'package:nextreader/features/translation/domain/reading_rules.dart';
import 'package:nextreader/features/translation/domain/translation_settings.dart';

void readingRuleTests() {
  group('Reading rules', () {
    late NativeLibrary library;
    late SettingsStore store;

    SettingsStore reopen() => SettingsStore(database: library.database);

    setUp(() async {
      final directory = await Directory.systemTemp.createTemp(
        'nextreader-rules-',
      );
      addTearDown(() => directory.delete(recursive: true));
      library = NativeLibrary(database: '${directory.path}/library.sqlite3');
      addTearDown(library.releaseIdleConnections);
      store = reopen();
    });

    Future<int> book(String title, String text) async =>
        (await library.saveBook(title, 'Ada', [
          (title: 'First', text: text),
        ])).id;

    Future<void> add(TextRule rule) async =>
        store.putRule(rule, revision: (await store.load()).rules.revision);

    Matcher failsWith(RuleIssue issue) => throwsA(
      isA<RuleFailure>().having((failure) => failure.issue, 'issue', issue),
    );

    testWidgets('a prepared checkpoint guards the native reader save', (
      _,
    ) async {
      final id = await book('Checkpoint', 'Opening.');
      ReaderPosition? opening;
      final result = await library.readPrepared(
        id,
        0,
        onPosition: (value) => opening = value,
      );
      expect(result.original.text, 'Opening.');
      expect(opening, await library.readerPosition(id));
      final saved = await library.savePosition(
        id,
        0,
        .25,
        expectedRevision: opening!.revision,
      );
      expect(saved.saved, isTrue);
      await library.position(id, 0, .75);
      final stale = await library.savePosition(
        id,
        0,
        1,
        expectedRevision: saved.current.revision,
      );
      expect(stale.saved, isFalse);
      expect(stale.current.progress, .75);
      expect((await library.contents(id)).single.wasRead, isFalse);
    });

    const filter = TextRule(
      id: '',
      kind: RuleKind.filter,
      source: r'^Visit .+\.com$',
      target: '',
      isRegex: true,
    );

    testWidgets(
      'reloads the provider and filters and rolls back invalid edits',
      (_) async {
        const server = TranslationServer(
          'http://127.0.0.1:54321',
          provider: TranslationProviderKind.openAiCompatible,
          model: 'local-model',
          prompt: 'Preserve names. 海',
          source: 'zh',
          target: 'en',
        );
        await store.setServer(server);
        await add(filter);
        await library.releaseIdleConnections();
        final second = reopen();
        final loaded = await second.load();
        expect(
          loaded.server?.endpoint,
          'http://127.0.0.1:54321/v1/chat/completions',
        );
        expect(loaded.server?.provider, server.provider);
        expect(loaded.server?.model, server.model);
        expect(loaded.server?.prompt, server.prompt);
        expect(loaded.server?.source, server.source);
        expect(loaded.server?.target, server.target);
        final saved = loaded.rules.entries.single;
        expect(saved.id, isNotEmpty);
        expect(saved.kind, RuleKind.filter);
        expect(saved.isRegex, isTrue);
        expect(saved.source, filter.source);
        await expectLater(
          second.putRule(
            TextRule(
              id: saved.id,
              kind: RuleKind.filter,
              source: r'(?=X)',
              target: '',
              isRegex: true,
            ),
            revision: loaded.rules.revision,
          ),
          failsWith(RuleIssue.pattern),
        );
        final unchanged = await store.load();
        expect(unchanged.rules.revision, loaded.rules.revision);
        expect(unchanged.rules.entries.single.source, filter.source);
        await second.reset();
        final reset = await reopen().load();
        expect(reset.server, isNull);
        expect(reset.rules.entries, isEmpty);
      },
    );

    testWidgets(
      'prepares reading and translation independently with scoped terms',
      (_) async {
        const raw = 'Xi Palace, Xi\nVisit books.com';
        final id = await book('Azure', raw);
        final other = await book('Indigo', raw);
        for (final entry in [
          const TextRule(
            id: '',
            kind: RuleKind.replacement,
            source: 'Xi',
            target: 'Blue',
          ),
          filter,
          const TextRule(
            id: '',
            kind: RuleKind.glossary,
            source: 'Blue',
            target: 'Sky',
          ),
          const TextRule(
            id: '',
            kind: RuleKind.glossary,
            source: 'Blue Palace',
            target: 'Citadel',
          ),
          const TextRule(
            id: '',
            kind: RuleKind.glossary,
            source: 'Citadel',
            target: 'Castle',
          ),
          TextRule(
            id: '',
            bookId: id,
            kind: RuleKind.glossary,
            source: 'BLUE',
            target: 'Sea',
            type: TermType.place,
            note: '海',
          ),
        ]) {
          await add(entry);
        }
        final reader = await library.readPrepared(id, 0);
        expect(reader.original, (title: 'First', text: raw));
        expect(reader.prepared, (title: 'First', text: 'Blue Palace, Blue'));
        expect(
          await store.prepareText(id, raw, glossary: false),
          reader.prepared.text,
        );
        expect(
          await store.prepareText(id, raw, glossary: true),
          'Citadel, Sea',
        );
        expect(
          await store.prepareText(other, raw, glossary: true),
          'Citadel, Sky',
        );
        expect(await library.read(id, 0), reader.original);
        final scoped = (await reopen().load()).rules.entries.last;
        expect(scoped.bookId, id);
        expect(scoped.type, TermType.place);
        expect(scoped.note, '海');
      },
    );

    testWidgets(
      'reordering survives restart and stale editors can reload and retry',
      (_) async {
        const raw = 'sun';
        final id = await book('Night', raw);
        await add(
          const TextRule(
            id: '',
            kind: RuleKind.replacement,
            source: raw,
            target: 'moon',
          ),
        );
        await add(filter);
        await add(
          const TextRule(
            id: '',
            kind: RuleKind.replacement,
            source: 'moon',
            target: 'star',
          ),
        );
        expect((await library.readPrepared(id, 0)).prepared.text, 'star');
        final second = reopen();
        final stale = (await second.load()).rules;
        final ids = stale.entries.map((entry) => entry.id).toList();
        await store.moveRule(ids.last, -1, revision: stale.revision);
        await expectLater(
          second.removeRule(ids.first, revision: stale.revision),
          failsWith(RuleIssue.stale),
        );
        await library.releaseIdleConnections();
        final reopened = (await reopen().load()).rules;
        expect(reopened.entries.map((entry) => entry.id), [
          ids.last,
          ids[1],
          ids.first,
        ]);
        expect((await library.readPrepared(id, 0)).prepared.text, 'moon');
        await second.removeRule(
          ids.first,
          revision: (await second.load()).rules.revision,
        );
        expect((await library.readPrepared(id, 0)).prepared.text, raw);
      },
    );

    testWidgets(
      'expansion errors leave the original chapter readable and recoverable',
      (_) async {
        final raw = 'x' * 4000;
        final id = await book('Seeds', raw);
        await add(
          TextRule(
            id: '',
            kind: RuleKind.replacement,
            source: 'x',
            target: '🌱' * 256,
          ),
        );
        await expectLater(
          store.prepareText(id, raw, glossary: true),
          failsWith(RuleIssue.expansion),
        );
        final fallback = await library.readPrepared(id, 0);
        expect(fallback.original.text, raw);
        expect(fallback.prepared, fallback.original);
        final rules = (await store.load()).rules;
        await store.putRule(
          TextRule(
            id: rules.entries.single.id,
            kind: RuleKind.replacement,
            source: 'x',
            target: 'y',
          ),
          revision: rules.revision,
        );
        expect((await library.readPrepared(id, 0)).prepared.text, 'y' * 4000);
        expect((await library.read(id, 0)).text, raw);
      },
    );
  });
}
