import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/more/presentation/info_pages.dart';
import 'package:nextreader/features/platform/platform_services.dart';
import 'package:nextreader/features/platform/presentation/platform_settings_page.dart';
import 'package:nextreader/l10n/app_strings.dart';

class _Preferences implements PlatformSettingsStore {
  PlatformAutomationSettings current = const PlatformAutomationSettings(
    quietStartHour: 21,
    quietEndHour: 6,
  );

  @override
  Future<PlatformAutomationSettings> load() async => current;

  @override
  Future<void> save(PlatformAutomationSettings settings) async {
    current = settings;
  }
}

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

void main() {
  testWidgets('Spanish preferences use the saved hours and dispatch a link', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(340, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _Preferences();
    final opened = <AppDeepLink>[];
    await tester.pumpWidget(
      _app(PlatformSettingsPage(store: store, onDeepLink: opened.add), 'es'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Notificaciones y plataforma'), findsOneWidget);
    expect(find.text('Notificaciones del sistema'), findsOneWidget);
    expect(find.textContaining('Tus preferencias se guardan.'), findsOneWidget);
    expect(find.textContaining('Horario de silencio'), findsOneWidget);
    expect(find.textContaining('21:00'), findsOneWidget);
    expect(find.textContaining('6:00'), findsOneWidget);
    expect(find.textContaining('22:00'), findsNothing);
    await _press(tester, find.text('Cada 24 h'));
    expect(store.current.backgroundUpdateIntervalHours, 24);
    await _press(tester, find.text('Abrir'));
    expect(opened.single.kind, DeepLinkKind.book);
    expect(opened.single.bookId, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('About, release notes, FAQs and tour work in Spanish', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 940));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_app(const AboutPage(), 'es'));
    await tester.pumpAndSettle();

    expect(find.text('Acerca de NextReader'), findsOneWidget);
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
    await tester.binding.setSurfaceSize(const Size(320, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _Preferences();
    await tester.pumpWidget(
      _app(PlatformSettingsPage(store: store), 'fa', scale: 1.5),
    );
    await tester.pumpAndSettle();
    expect(find.text('اعلان‌های سیستم'), findsOneWidget);
    await _press(tester, find.text('دستی'));
    expect(store.current.backgroundUpdateIntervalHours, 0);
    final input = find.byKey(const ValueKey('deeplink-input'));
    await tester.ensureVisible(input);
    await tester.pumpAndSettle();
    expect(Directionality.of(tester.element(input)), TextDirection.rtl);
    expect(tester.widget<TextField>(input).textDirection, TextDirection.ltr);
    expect(tester.takeException(), isNull);
  });
}
