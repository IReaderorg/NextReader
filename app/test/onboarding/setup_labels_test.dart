import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/onboarding/onboarding_screen.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'onboarding_screen_test.dart' show choose, mount;
import 'setup_repository.dart';

void main() {
  testWidgets(
    'Spanish setup explains private storage and keeps a failed finish retryable',
    (tester) async {
      final repository = SetupRepository()..denied = true;
      var completed = 0;
      await mount(
        tester,
        repository,
        locale: const Locale('es'),
        onComplete: () => completed++,
      );
      final s = tester.element(find.byType(OnboardingScreen)).l10n;
      expect(find.text(s.optionsGuide), findsOneWidget);
      await choose(tester, s.getStarted);
      expect(find.textContaining('almacenamiento privado'), findsOneWidget);
      await choose(tester, s.selectFolder);
      expect(
        find.textContaining('No se pudo acceder a esa carpeta'),
        findsOneWidget,
      );
      expect(find.textContaining('hidden-path'), findsNothing);
      await choose(tester, s.useAppStorage);
      expect(find.textContaining('No necesitas una cuenta'), findsOneWidget);
      repository.failSave = true;
      await choose(tester, s.completeSetup);
      expect(
        find.textContaining('No se pudo guardar la configuración'),
        findsOneWidget,
      );
      expect(find.textContaining('hidden-diagnostic'), findsNothing);
      expect(completed, 0);
      repository.failSave = false;
      await choose(tester, s.completeSetup);
      expect(completed, 1);
      expect(repository.completed, [(sync: false, share: false)]);
    },
  );
}
