import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';
import 'package:omnira/features/sources/domain/registry.dart';
import 'package:omnira/features/sources/domain/source.dart';
import 'package:omnira/features/sources/domain/wasm_backend.dart';
import 'package:omnira/features/sources/presentation/installed_source_tile.dart';
import 'package:omnira/features/sources/presentation/source_badge.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'fixtures.dart';

final _repo = Uri.parse('https://sources.example.org/index.json');
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

WasmRepoEntry _row({
  bool adult = false,
  String? image = 'https://sources.example.org/icon.png',
}) => WasmRepoEntry(
  id: testSource.id,
  name: testSource.name,
  language: testSource.language,
  version: testSource.version,
  abi: supportedWasmAbi,
  adult: adult,
  origins: testSource.origins,
  coverOrigins: testSource.coverOrigins,
  wasmUrl: 'https://sources.example.org/source.wasm',
  sha256: testSource.sha256,
  iconUrl: image,
);

class _CountingRegistry extends SourceRegistry {
  _CountingRegistry(super.repository);
  int lookups = 0;
  @override
  InstalledSource? find(String id) {
    lookups++;
    return super.find(id);
  }
}

class _Store implements SourceRepository, SourceArtwork {
  List<InstalledSource> rows = [];
  final previews = <(Uri, WasmRepoEntry)>[];
  final local = <Source>[];
  Future<Uint8List?> Function() reply = () async => _png;

  @override
  Future<List<InstalledSource>> load() async => rows;
  @override
  Future<void> save(List<InstalledSource> next) async {
    rows = next;
  }

  @override
  Future<Uint8List?> repositoryIcon(Uri repository, WasmRepoEntry entry) {
    previews.add((repository, entry));
    return reply();
  }

  @override
  Future<Uint8List?> sourceIcon(Source source) {
    local.add(source);
    return reply();
  }
}

Widget _app(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('a mobile source fits inline with three full-size actions', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg),
            child: InstalledSourceTile(
              name: 'Archive',
              language: 'en',
              version: 2,
              adult: false,
              enabled: true,
              discover: true,
              isPinned: false,
              togglePin: () => calls.add('pin'),
              setEnabled: (_) => fail('unexpected activation'),
              onTap: () => calls.add('open'),
              onLongPress: () => calls.add('manage'),
              onRemove: () => calls.add('remove'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.byType(InstalledSourceTile);
    expect(MediaQuery.sizeOf(tester.element(tile)).width, 360);
    expect(tester.getSize(tile).height, lessThan(96));
    final s = tester.element(tile).l10n;
    for (final label in [
      s.sourceHubPin,
      s.sourceHubRemove,
      s.sourceManagerActions('Archive'),
    ]) {
      final control = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == label,
      );
      expect(tester.getSize(control).shortestSide, greaterThanOrEqualTo(48));
      expect(
        tester.getRect(control).left,
        greaterThanOrEqualTo(tester.getRect(find.text('Archive')).right),
      );
      await tester.tap(control);
    }
    await tester.tap(find.text('Archive'));
    expect(calls, ['pin', 'remove', 'manage', 'open']);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a cached list child requests repository bytes only on first paint',
    (tester) async {
      final store = _Store();
      final registry = _CountingRegistry(store);
      final entry = _row();
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final badge = SourceBadge.repository(registry, store, _repo, entry);
      expect(
        registry.lookups,
        0,
        reason:
            'Building the list must not scan installations before a row mounts',
      );
      await tester.pumpWidget(
        _app(
          SizedBox(
            height: 100,
            child: ListView(
              controller: controller,
              children: [
                const SizedBox(height: 180),
                Center(child: badge),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SourceBadge, skipOffstage: false), findsOneWidget);
      expect(store.previews, isEmpty);
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect(store.previews, [(_repo, entry)]);
      expect(find.byType(Image), findsOneWidget);
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.excludeFromSemantics, isTrue);
      expect(image.image, isA<ResizeImage>());
    },
  );

  testWidgets(
    'a slow previous icon cannot replace a newer review of the same source',
    (tester) async {
      final store = _Store();
      final registry = SourceRegistry(store);
      final previous = Completer<Uint8List?>();
      store.reply = () => previous.future;
      final old = _row();
      final latest = _row();
      Future<void> show(WasmRepoEntry entry) async {
        await tester.pumpWidget(
          _app(SourceBadge.repository(registry, store, _repo, entry)),
        );
        await tester.pumpAndSettle();
      }

      await show(old);
      expect(find.text('O'), findsOneWidget);
      store.reply = () async => null;
      await show(latest);
      previous.complete(_png);
      await tester.pumpAndSettle();
      await show(latest);
      expect(store.previews, [(_repo, old), (_repo, latest)]);
      expect(find.byType(Image), findsNothing);
      expect(find.text('O'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'revoking a review ignores pending bytes and permits a fresh request',
    (tester) async {
      final store = _Store();
      final registry = SourceRegistry(store);
      final pending = Completer<Uint8List?>();
      final entry = _row();
      var active = true;
      Future<void> show() async {
        await tester.pumpWidget(
          _app(
            SourceBadge.repository(
              registry,
              store,
              _repo,
              entry,
              active: () => active,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      store.reply = () => pending.future;
      await show();
      active = false;
      await show();
      pending.complete(_png);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(store.previews, hasLength(1));
      active = true;
      store.reply = () async => _png;
      await show();
      expect(store.previews, hasLength(2));
      expect(find.byType(Image), findsOneWidget);
      active = false;
      await show();
      expect(find.byType(Image), findsNothing);
      expect(store.previews, hasLength(2));
    },
  );

  testWidgets(
    'missing approvals, hidden sources, inactive pins and adapter errors use the monogram',
    (tester) async {
      final store = _Store();
      final registry = SourceRegistry(store);
      final item = _row();
      for (final badge in [
        SourceBadge.repository(registry, store, null, item),
        SourceBadge.repository(registry, store, _repo, _row(adult: true)),
        SourceBadge.repository(registry, store, _repo, _row(image: null)),
        SourceBadge.repository(
          registry,
          store,
          _repo,
          item,
          active: () => false,
        ),
      ]) {
        await tester.pumpWidget(_app(badge));
        await tester.pumpAndSettle();
        expect(find.text('O'), findsOneWidget);
      }
      expect(store.previews, isEmpty);
      store.reply = () => throw StateError('private?token=redacted');
      await tester.pumpWidget(
        _app(SourceBadge.repository(registry, store, _repo, item)),
      );
      await tester.pumpAndSettle();
      expect(store.previews, [(_repo, item)]);
      expect(find.text('O'), findsOneWidget);
      expect(find.textContaining('private'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'installed artwork stays local and is released on memory pressure or disable',
    (tester) async {
      final store = _Store()..rows = [InstalledSource(testSource, _repo, true)];
      final registry = SourceRegistry(store);
      await registry.load();
      await tester.pumpWidget(_app(SourceBadge.current(registry, testSource)));
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(store.local, [testSource]);
      tester.binding.handleMemoryPressure();
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(store.local, hasLength(1));
      await registry.enable(testSource.id, false);
      await tester.pumpAndSettle();
      expect(find.text('O'), findsOneWidget);
      expect(store.local, hasLength(1));
      await registry.enable(testSource.id, true);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsOneWidget);
      expect(store.local, hasLength(2));
      expect(store.previews, isEmpty);
    },
  );

  testWidgets(
    'late replies after removal or a memory warning cannot restore pixels',
    (tester) async {
      final store = _Store();
      final registry = SourceRegistry(store);
      for (final remove in [false, true]) {
        final pending = Completer<Uint8List?>();
        store.reply = () => pending.future;
        await tester.pumpWidget(
          _app(SourceBadge.repository(registry, store, _repo, _row())),
        );
        await tester.pumpAndSettle();
        if (remove) {
          await tester.pumpWidget(_app(const SizedBox.shrink()));
        } else {
          tester.binding.handleMemoryPressure();
          await tester.pumpAndSettle();
        }
        pending.complete(_png);
        await tester.pumpAndSettle();
        expect(find.byType(Image), findsNothing);
        expect(tester.takeException(), isNull);
      }
      expect(store.previews, hasLength(2));
    },
  );

  testWidgets(
    'a 320-wide large-text RTL E-Ink row keeps its name, pin and keyboard activation',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final item = InstalledSource(testSource, _repo, true);
      final store = _Store()..rows = [item];
      final registry = SourceRegistry(store);
      await registry.load();
      var taps = 0;
      var pins = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('fa'),
          supportedLocales: AppStrings.supportedLocales,
          localizationsDelegates: AppStrings.delegates,
          theme: ReaderDesign.theme(Palette.ink, Brightness.light),
          home: Scaffold(
            body: MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 680),
                textScaler: TextScaler.linear(1.8),
              ),
              child: InstalledSourceTile(
                artwork: SourceBadge.installed(registry, item),
                name: testSource.name,
                language: testSource.language,
                version: testSource.version,
                adult: false,
                enabled: true,
                discover: true,
                isPinned: false,
                togglePin: () => pins++,
                setEnabled: (_) {},
                onTap: () => taps++,
                onLongPress: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final name = find.text(testSource.name);
      final context = tester.element(name);
      expect(Directionality.of(context), TextDirection.rtl);
      final pin = find.byTooltip(context.l10n.sourceHubPin);
      final menu = find.byTooltip(
        context.l10n.sourceManagerActions(testSource.name),
      );
      expect(pin.hitTestable(), findsOneWidget);
      expect(menu.hitTestable(), findsOneWidget);
      expect(
        tester.getRect(pin).top,
        greaterThanOrEqualTo(tester.getRect(name).bottom),
      );
      expect(tester.getRect(pin).overlaps(tester.getRect(menu)), isFalse);
      expect(find.byType(Image), findsOneWidget);
      expect(
        tester.getCenter(find.byType(SourceBadge)).dx,
        greaterThan(tester.getCenter(name).dx),
      );
      expect(find.bySemanticsLabel('O'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(taps + pins, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
