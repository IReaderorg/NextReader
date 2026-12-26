import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/features/onboarding/onboarding_screen.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:nextreader/settings.dart';

import 'setup_repository.dart';

Future<ReadingPreferences> mount(
  WidgetTester tester,
  SetupRepository repository, {
  Locale? locale,
  bool large = false,
  VoidCallback? onComplete,
}) async {
  final settings = ReadingPreferences(null);
  addTearDown(settings.dispose);
  // Like the app root, replace the busy setup screen only after a successful save.
  final finished = ValueNotifier(false);
  addTearDown(finished.dispose);
  await tester.pumpWidget(
    ListenableBuilder(
      listenable: Listenable.merge([settings, finished]),
      builder: (context, _) => MaterialApp(
        theme: ReaderDesign.theme(Palette.night, Brightness.dark),
        locale: AppStrings.localeFor(settings.languageTag) ?? locale,
        localizationsDelegates: AppStrings.delegates,
        supportedLocales: AppStrings.supportedLocales,
        localeListResolutionCallback: AppStrings.resolve,
        builder: (context, child) => !large
            ? child!
            : MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(2),
                  disableAnimations: true,
                ),
                child: child!,
              ),
        home: finished.value
            ? const SizedBox.shrink()
            : OnboardingScreen(
                settings: settings,
                repository: repository,
                onComplete: () {
                  finished.value = true;
                  onComplete?.call();
                },
              ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return settings;
}

Future<void> choose(WidgetTester tester, String label) async {
  final item = find.text(label);
  await tester.ensureVisible(item);
  await tester.pumpAndSettle();
  await tester.tap(item);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'language follows the supported system locale until the user explicitly changes it',
    (tester) async {
      final settings = await mount(
        tester,
        SetupRepository(),
        locale: const Locale('es', 'MX'),
      );
      expect(find.byType(BrandMark), findsOneWidget);
      expect(find.text('Bienvenido a Omnira'), findsOneWidget);
      expect(find.text('Español'), findsOneWidget);
      expect(settings.languageTag, isEmpty);
      await choose(tester, 'Idioma de la aplicación');
      await choose(tester, 'English');
      expect(settings.languageTag, 'en');
      expect(find.text('Welcome to Omnira'), findsOneWidget);
      await choose(tester, 'Get Started');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Welcome to Omnira'), findsOneWidget);
      expect(settings.languageTag, 'en');
    },
  );

  testWidgets(
    'cancellation and denial leave private storage usable without exposing platform errors',
    (tester) async {
      final repository = SetupRepository();
      var completions = 0;
      await mount(
        tester,
        repository,
        locale: const Locale('xx'),
        onComplete: () => completions++,
      );
      expect(find.text('English'), findsOneWidget);
      await choose(tester, 'Get Started');
      await choose(tester, 'Select Folder');
      expect(repository.completed, isEmpty);
      repository.denied = true;
      await choose(tester, 'Select Folder');
      expect(find.textContaining('hidden-path'), findsNothing);
      expect(find.textContaining('Could not access'), findsOneWidget);
      await choose(tester, 'Use App Storage Instead');
      expect(find.text('Offline Mode'), findsOneWidget);
      expect(find.byType(SwitchListTile), findsNothing);
      repository.failSave = true;
      await choose(tester, 'Complete Setup');
      expect(find.textContaining('hidden-diagnostic'), findsNothing);
      expect(completions, 0);
      expect(find.byType(OnboardingScreen), findsOneWidget);
      repository.failSave = false;
      await choose(tester, 'Complete Setup');
      expect(completions, 1);
      expect(find.byType(OnboardingScreen), findsNothing);
      expect(repository.completed, [(sync: false, share: false)]);
    },
  );

  testWidgets('available community features are independent and opt-in', (
    tester,
  ) async {
    final repository = SetupRepository()
      ..label = 'Books'
      ..canSync = true
      ..canShareTranslations = true;
    await mount(tester, repository);
    await choose(tester, 'Get Started');
    await choose(tester, 'Select Folder');
    expect(repository.pickers, 1);
    final choices = tester.widgetList<SwitchListTile>(
      find.byType(SwitchListTile),
    );
    expect(choices.map((c) => c.value), [false, false]);
    await choose(tester, 'Cloud Sync');
    expect(repository.completed, isEmpty);
    await choose(tester, 'Complete Setup');
    expect(repository.completed, [(sync: true, share: false)]);
  });

  testWidgets(
    'a narrow RTL setup remains usable at 200% without folder support',
    (tester) async {
      tester.view.physicalSize = const Size(320, 580);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = SetupRepository()..canChooseFolder = false;
      await mount(tester, repository, locale: const Locale('fa'), large: true);
      expect(
        Directionality.of(tester.element(find.byType(BrandMark))),
        TextDirection.rtl,
      );
      await choose(tester, 'شروع کنید');
      expect(find.text('انتخاب پوشه'), findsNothing);
      await choose(tester, 'ادامه');
      await choose(tester, 'تکمیل تنظیمات');
      expect(repository.pickers, 0);
      expect(repository.completed, [(sync: false, share: false)]);
      expect(tester.takeException(), isNull);
    },
  );
}
