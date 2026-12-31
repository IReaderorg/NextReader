import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:omnira/features/more/presentation/info_pages.dart';
import 'package:omnira/features/platform/platform_services.dart';
import 'package:omnira/features/platform/presentation/platform_controls.dart';
import 'package:omnira/l10n/app_strings.dart';

Widget _app(Widget page, String language, {double scale = 1}) => MaterialApp(
  locale: Locale(language),
  supportedLocales: AppStrings.supportedLocales,
  localizationsDelegates: AppStrings.delegates,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: page,
);

Future<void> _press(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void _withoutScheduler(WidgetTester tester) {
  const channel = MethodChannel('dev.omnira.app/notifications');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    expect(call.method, 'supportsDownloadScheduling');
    return false;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
}

void main() {
  testWidgets('Spanish download limits and deep links are usable', (
    tester,
  ) async {
    _withoutScheduler(tester);
    await tester.binding.setSurfaceSize(const Size(340, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final opened = <AppDeepLink>[];
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                const DownloadPolicySection(),
                DeepLinkTesterSection(onDeepLink: opened.add),
              ],
            ),
          ),
        ),
        'es',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Notificaciones del sistema'), findsOneWidget);
    expect(find.textContaining('datos móviles'), findsOneWidget);
    expect(find.textContaining('Horario de silencio'), findsNothing);
    expect(find.text('Cada 24 h'), findsNothing);
    expect(find.byType(SwitchListTile), findsNothing);
    await _press(tester, find.text('Abrir'));
    expect(opened.single.kind, DeepLinkKind.book);
    expect(opened.single.bookId, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Android notification settings remain available without enabling alerts',
    (tester) async {
      const channel = MethodChannel('dev.omnira.app/notifications');
      final messenger = tester.binding.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'supportsDownloadScheduling') return false;
        calls.add(call.method);
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        _app(
          const Scaffold(
            body: SingleChildScrollView(child: DownloadPolicySection()),
          ),
          'es',
        ),
      );
      await tester.pumpAndSettle();
      final labels = tester.element(find.byType(DownloadPolicySection)).l10n;
      expect(calls, isEmpty);
      await _press(tester, find.text(labels.optionsAndroid));
      expect(calls, ['openNotificationSettings']);
      expect(find.text(labels.optionsAndroidFallback), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('About, release notes, FAQs and tour work in Spanish', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 940));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_app(const AboutPage(), 'es'));
    await tester.pumpAndSettle();

    expect(find.text('Acerca de Omnira'), findsOneWidget);
    expect(find.text('Versiones en GitHub'), findsOneWidget);
    expect(find.text('Licencias de código abierto'), findsOneWidget);
    await _press(tester, find.text('Registro de cambios'));
    expect(
      find.text('Vista previa de la migración de IReader'),
      findsOneWidget,
    );
    await _press(tester, find.byTooltip('Atrás'));
    await _press(tester, find.text('Ayuda y preguntas frecuentes'));
    await _press(tester, find.text('¿Cómo añado fuentes de novelas?'));
    expect(find.textContaining('SHA-256'), findsOneWidget);
    await _press(tester, find.text('Guía interactiva de inicio rápido'));
    expect(find.text('Paso 1 de 4'), findsOneWidget);
    for (var i = 2; i <= 4; i++) {
      await _press(tester, find.byType(FilledButton));
      expect(find.text('Paso $i de 4'), findsOneWidget);
    }
    await _press(tester, find.byType(FilledButton));
    expect(find.byType(HelpPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scaled RTL tour retains the current step on a locale change', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const guide = QuickStartTutorialPage();
    await tester.pumpWidget(_app(guide, 'es', scale: 1.6));
    await tester.pumpAndSettle();
    await _press(tester, find.byType(FilledButton));
    expect(find.text('Paso 2 de 4'), findsOneWidget);

    await tester.pumpWidget(_app(guide, 'ar', scale: 1.6));
    await tester.pumpAndSettle();
    final heading = find.text('دليل البدء السريع');
    expect(Directionality.of(tester.element(heading)), TextDirection.rtl);
    expect(find.text('مصادر WASM الخارجية'), findsOneWidget);
    expect(find.text('Paso 2 de 4'), findsNothing);
    await _press(tester, find.text('السابق'));
    expect(find.text('تنظيم المكتبة'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      await _press(tester, find.byType(FilledButton));
      expect(tester.takeException(), isNull);
    }
    expect(find.text('الاستماع والنسخ الاحتياطي'), findsOneWidget);
  });

  testWidgets('Persian device options fit a narrow screen at large text', (
    tester,
  ) async {
    _withoutScheduler(tester);
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(
        const Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [DownloadPolicySection(), DeepLinkTesterSection()],
            ),
          ),
        ),
        'fa',
        scale: 1.5,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('اعلان‌های سیستم'), findsOneWidget);
    expect(find.textContaining('اینترنت همراه'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    final input = find.byKey(const ValueKey('deeplink-input'));
    await tester.ensureVisible(input);
    await tester.pumpAndSettle();
    expect(Directionality.of(tester.element(input)), TextDirection.rtl);
    expect(tester.widget<TextField>(input).textDirection, TextDirection.ltr);
    expect(tester.takeException(), isNull);
  });
}
