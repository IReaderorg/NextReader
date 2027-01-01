import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/chapter_body.dart';
import 'package:omnira/features/preferences/presentation/preference_pages.dart';
import 'package:omnira/features/reader/domain/reader_options.dart';
import 'package:omnira/features/reader/presentation/reader_navigation.dart'
    show ChapterFindBar;
import 'package:omnira/features/reader/presentation/reader_page.dart';
import 'package:omnira/features/security/domain/app_lock.dart';
import 'package:omnira/features/security/presentation/privacy_gate.dart';
import 'package:omnira/features/security/security_controller.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/preview.dart';
import 'package:omnira/features/reader/presentation/preferences_sheet.dart';
import 'package:omnira/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/feature_locale.dart';
import '../security/session_case.dart' show TestVault, TestVerifier;

const _channel = MethodChannel('dev.omnira.app/display');
const _slider = Key('reader-brightness');

class _RejectingStore extends Fake implements SharedPreferences {
  @override
  bool containsKey(String key) => false;
  @override
  Object? get(String key) => null;
  @override
  double? getDouble(String key) => null;
  @override
  bool? getBool(String key) => null;
  @override
  String? getString(String key) => null;
  @override
  Future<bool> setString(String key, String value) async => false;
}

ReaderOptions _saved(Object? percent, {Object? custom = true}) {
  final data = jsonDecode(const ReaderOptions(weight: 600).encode()) as Map;
  data['customBrightness'] = custom;
  data['brightness'] = percent;
  return ReaderOptions.restore(jsonEncode(data));
}

List<int?> _display({Future<bool> Function(int?)? reply}) {
  final calls = <int?>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    expect(call.method, 'readerBrightness');
    final level = call.arguments as int?;
    calls.add(level);
    return reply == null ? true : await reply(level);
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  return calls;
}

Future<AppStrings> _read(
  WidgetTester tester,
  ReadingPreferences settings, {
  SecurityController? security,
}) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final library = PreviewLibrary(empty: true);
  final book = await library.saveBook('Local', 'Reader', const [
    (title: 'Start', text: 'A short chapter.'),
  ]);
  final page = ReaderPage(
    book: book,
    library: library,
    chapters: await library.contents(book.id),
    start: 0,
    settings: settings,
  );
  await tester.pumpWidget(
    ReadingScope(
      preferences: settings,
      child: localizedFeature(
        security == null
            ? page
            : PrivacyGate(controller: security, child: page),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(ReaderPage)).l10n;
}

Future<void> _colors(WidgetTester tester, AppStrings labels) async {
  await tapVisible(tester, find.text(labels.settings));
  await tapVisible(tester, find.text(labels.readerColors));
}

void main() {
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets(
    'a failed preference write rolls back the switch without a display request',
    (tester) async {
      final settings = ReadingPreferences(_RejectingStore());
      addTearDown(settings.dispose);
      final calls = _display();
      await tester.pumpWidget(
        localizedFeature(Scaffold(body: PreferencesSheet(settings: settings))),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(PreferencesSheet)).l10n;
      await tapVisible(tester, find.text(labels.readerColors));
      await tapVisible(tester, find.text(labels.customBrightness));
      expect(tester.widget<Slider>(find.byKey(_slider)).onChanged, isNull);
      expect(find.text(labels.readerOptionFailed), findsOneWidget);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'keyboard edits in full reader preferences apply only on return',
    (tester) async {
      final calls = _display();
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(_saved(30));
      await _read(tester, settings);
      final page = showReaderPreferences(
        tester.element(find.byType(ReaderPage)),
        settings,
      );
      await tester.pumpAndSettle();
      expect(calls, [30, null]);
      bool focused() =>
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<Slider>()
              ?.key ==
          _slider;
      for (var i = 0; i < 36 && !focused(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
      }
      expect(focused(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(find.byKey(_slider)).value, 31);
      expect(calls, [30, null]);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await page;
      expect(calls, [30, null, 31]);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'a reader inherits brightness until enabled and restores it while covered',
    (tester) async {
      final calls = _display();
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      final strings = await _read(tester, settings);
      expect(calls, isEmpty);
      await _colors(tester, strings);
      final toggle = find.text('Brillo personalizado');
      expect(toggle, findsOneWidget);
      expect(find.textContaining('brillo del sistema'), findsOneWidget);
      final slider = find.byKey(_slider);
      expect(tester.widget<Slider>(slider).onChanged, isNull);
      await tapVisible(tester, toggle);
      expect(tester.widget<Slider>(slider).value, 50);
      expect(calls, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(calls, [50]);
      await _colors(tester, strings);
      expect(calls, [50, null]);
      await tapVisible(tester, toggle);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(calls, [50, null]);
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'Find temporarily restores legible controls over a dimmed chapter',
    (tester) async {
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(_saved(0));
      final calls = _display();
      await _read(tester, settings);
      await tester.tapAt(tester.getCenter(find.byType(ChapterBody)));
      await tester.pumpAndSettle();
      expect(calls, [0]);
      final readerFocus = Focus.of(tester.element(find.byType(Scaffold)));
      final bar = find.byType(ChapterFindBar);
      // The chapter's SelectableText also owns a read-only EditableText.
      final writable = find.byWidgetPredicate(
        (widget) => widget is EditableText && !widget.readOnly,
        description: 'writable text input',
      );
      expect(writable, findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(bar, findsOneWidget);
      expect(writable, findsOneWidget);
      final query = find.descendant(of: bar, matching: writable);
      expect(query, findsOneWidget);
      expect(
        tester.widget<EditableText>(query).focusNode.hasPrimaryFocus,
        isTrue,
      );
      expect(calls, [0, null]);
      await tester.tap(
        find.descendant(of: bar, matching: find.byType(CloseButton)),
      );
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(writable, findsNothing);
      expect(readerFocus.hasPrimaryFocus, isTrue);
      expect(calls, [0, null, 0]);
      expect(settings.readerOptions.windowBrightness, 0);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(calls, [0, null, 0, null]);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'the darkest setting only dims the page until a center tap shows controls',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);
      final calls = _display();
      final labels = await _read(tester, settings);
      final toggle = find.text(labels.customBrightness);
      await _colors(tester, labels);
      await tapVisible(tester, toggle);
      final slider = tester.widget<Slider>(find.byKey(_slider));
      slider.onChanged!(0);
      slider.onChangeEnd!(0);
      await tester.pumpAndSettle();
      final reopened = ReadingPreferences(store);
      addTearDown(reopened.dispose);
      expect(reopened.readerOptions.windowBrightness, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(calls, isEmpty);

      Future<void> tapCenter() async {
        await tester.tapAt(tester.getCenter(find.byType(ChapterBody)));
        await tester.pumpAndSettle();
      }

      await tapCenter();
      expect(calls, [0]);
      await tapCenter();
      expect(calls, [0, null]);
      await settings.saveReaderOptions(_saved(9));
      await tester.pumpAndSettle();
      expect(calls, [0, null]);
      await tapCenter();
      expect(calls, [0, null, 9]);
      await tapCenter();
      expect(calls, [0, null, 9, null]);
      await _colors(tester, labels);
      await tapVisible(tester, toggle);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tapCenter();
      expect(settings.readerOptions.windowBrightness, isNull);
      expect(settings.readerOptions.brightness, 9);
      expect(calls, [0, null, 9, null]);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'Arabic large text keeps the full range and one committed adjustment',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final settings = ReadingPreferences(store);
      addTearDown(settings.dispose);
      final calls = _display();
      await tester.pumpWidget(
        localizedFeature(
          Scaffold(body: PreferencesSheet(settings: settings)),
          language: 'ar',
          scale: 1.6,
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(PreferencesSheet)).l10n;
      await tapVisible(tester, find.text(labels.readerColors));
      final toggle = find.text('سطوع مخصص');
      expect(toggle, findsOneWidget);
      await tapVisible(tester, toggle);
      final control = find.byKey(_slider);
      await tester.ensureVisible(control);
      await tester.pumpAndSettle();
      final slider = tester.widget<Slider>(control);
      expect(slider.min, 0);
      expect(slider.max, 50);
      expect(
        slider.semanticFormatterCallback!(20),
        labels.readerOptionSemantics(
          labels.brightness,
          labels.readerProgressPercent(20),
        ),
      );
      final initial = settings.readerOptions.encode();
      slider.onChanged!(25);
      await tester.pump();
      expect(tester.widget<Slider>(control).value, 25);
      expect(settings.readerOptions.encode(), initial);
      slider.onChangeEnd!(25);
      await tester.pumpAndSettle();
      expect(
        ReadingPreferences(store).readerOptions.encode(),
        settings.readerOptions.encode(),
      );
      await tapVisible(tester, toggle);
      expect(tester.widget<Slider>(control).onChanged, isNull);
      await tapVisible(tester, toggle);
      expect(tester.widget<Slider>(control).value, 25);
      String value(int n) => labels.readerOptionSemantics(
        labels.brightness,
        labels.readerProgressPercent(n),
      );
      expect(Directionality.of(tester.element(control)), TextDirection.rtl);
      expect(
        find.semantics.byValue(value(25)).evaluate().single,
        isSemantics(
          value: value(25),
          increasedValue: value(26),
          decreasedValue: value(24),
          hasIncreaseAction: true,
          hasDecreaseAction: true,
        ),
      );
      tester.semantics.decrease(find.semantics.byValue(value(25)));
      await tester.pumpAndSettle();
      expect(tester.widget<Slider>(control).value, 24);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'unsupported windows explain the limit and preserve an Android choice',
    (tester) async {
      final calls = _display();
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(_saved(25));
      final saved = settings.readerOptions.encode();
      final strings = await _read(tester, settings);
      await _colors(tester, strings);
      final toggle = find.ancestor(
        of: find.text(strings.customBrightness),
        matching: find.byType(SwitchListTile),
      );
      expect(toggle, findsOneWidget);
      expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(
        find.text('Solo disponible en la aplicación para Android.'),
        findsOneWidget,
      );
      expect(find.byKey(_slider), findsNothing);
      expect(settings.readerOptions.encode(), saved);
      expect(calls, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets(
    'invalid or unrequested values never change the reading window',
    (tester) async {
      final calls = _display();
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await _read(tester, settings);
      for (final options in [
        for (final level in [null, -1, 51, 100, '20', 25.5]) _saved(level),
        _saved(25, custom: false),
        _saved(25, custom: 'true'),
      ]) {
        await settings.saveReaderOptions(options);
        await tester.pumpAndSettle();
        expect(settings.readerOptions.weight, 600);
      }
      expect(calls, isEmpty);
      await settings.saveReaderOptions(_saved(10));
      await tester.pumpAndSettle();
      expect(calls, [10]);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(calls, [10, null]);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'a late denial cannot release a newer brightness request',
    (tester) async {
      final pending = Completer<bool>();
      final calls = _display(
        reply: (level) async => level == 20 ? await pending.future : true,
      );
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(_saved(20));
      await _read(tester, settings);
      expect(calls, [20]);
      await settings.saveReaderOptions(_saved(35));
      await tester.pumpAndSettle();
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(calls, [20, 35]);
      expect(find.byType(SnackBar), findsNothing);
      // Transient focus loss keeps custom brightness; only detached releases it.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(calls, [20, 35]);
      for (final state in const [
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.detached,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(calls, [20, 35, null]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(calls, [20, 35, null, 35]);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'a failed change restores the prior level, warns once and retries on return',
    (tester) async {
      var denied = true;
      final calls = _display(
        reply: (level) async {
          if (level != null && denied) {
            throw PlatformException(
              code: 'denied',
              message: 'private diagnostic',
            );
          }
          return true;
        },
      );
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(_saved(20));
      final labels = await _read(tester, settings);
      expect(calls, [20, null]);
      expect(
        find.textContaining('No se pudo cambiar el brillo'),
        findsOneWidget,
      );
      expect(find.textContaining('private diagnostic'), findsNothing);
      await settings.update(size: 23);
      await tester.pumpAndSettle();
      expect(calls, [20, null]);
      await _colors(tester, labels);
      denied = false;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(calls.last, 20);
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'replacing a reader ignores a stale reply from the previous session',
    (tester) async {
      final pending = Completer<bool>();
      final calls = _display(
        reply: (level) async => level == 20 ? await pending.future : true,
      );
      final first = ReadingPreferences(null);
      final next = ReadingPreferences(null);
      addTearDown(first.dispose);
      addTearDown(next.dispose);
      await first.saveReaderOptions(_saved(20));
      await next.saveReaderOptions(_saved(45));
      await _read(tester, first);
      final page = tester.widget<ReaderPage>(find.byType(ReaderPage));
      final navigator = Navigator.of(tester.element(find.byType(ReaderPage)));
      unawaited(
        navigator.pushReplacement<void, void>(
          MaterialPageRoute(
            builder: (_) => ReadingScope(
              preferences: next,
              child: ReaderPage(
                book: page.book,
                library: page.library,
                chapters: page.chapters,
                start: 0,
                settings: next,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(calls, [20, null, 45]);
      pending.complete(false);
      await tester.pumpAndSettle();
      expect(calls, [20, null, 45]);
      expect(find.byType(SnackBar), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      expect(calls, [20, null, 45, null]);
    },
    variant: android,
    skip: kIsWeb,
  );

  testWidgets(
    'a lock cover releases the window until unlock',
    (tester) async {
      final calls = _display();
      final security = SecurityController(
        AppLock(TestVault(), TestVerifier()),
        protect: (_) async => true,
        authenticate: (_) async => true,
        supportsDevice: () async => false,
      );
      addTearDown(security.dispose);
      final settings = ReadingPreferences(null);
      addTearDown(settings.dispose);
      await settings.saveReaderOptions(_saved(30));
      await _read(tester, settings, security: security);
      await security.run(
        () => security.session.setSecret(SecretKind.pin, '5381'),
      );
      await tester.pumpAndSettle();
      expect(calls, [30]);
      security.lockNow();
      await tester.pumpAndSettle();
      expect(calls, [30, null]);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(calls, [30, null]);
      await security.run(() => security.session.unlock('5381'));
      await tester.pumpAndSettle();
      expect(calls, [30, null, 30]);
      expect(tester.takeException(), isNull);
    },
    variant: android,
    skip: kIsWeb,
  );
}
