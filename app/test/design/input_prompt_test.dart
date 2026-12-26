import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/input_prompt.dart';
import 'package:nextreader/l10n/app_strings.dart';

Future<BuildContext> _mount(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('es'),
      supportedLocales: AppStrings.supportedLocales,
      localizationsDelegates: AppStrings.delegates,
      home: const Scaffold(),
    ),
  );
  await tester.pumpAndSettle();
  return tester.element(find.byType(Scaffold));
}

void main() {
  testWidgets('a completed submission dismisses only its own dialog', (
    tester,
  ) async {
    final context = await _mount(tester);
    final strings = context.l10n;
    final pending = Completer<void>();
    final prompt = showInputPrompt(
      context,
      title: strings.title,
      action: strings.save,
      fields: [PromptField('title', strings.title, initial: 'Saved')],
      submit: (_) => pending.future,
      errorText: (s, _) => s.syncConfigService,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(strings.save));
    await tester.pump();
    final overlay = showDialog<void>(
      context: context,
      builder: (context) => const AlertDialog(title: Text('Later dialog')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    pending.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Later dialog'), findsOneWidget);
    expect(find.byType(EditableText, skipOffstage: false), findsNothing);
    expect(await prompt, ['Saved']);
    Navigator.pop(context);
    await overlay;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Tab traverses protected fields and cancellation submits nothing',
    (tester) async {
      final context = await _mount(tester);
      final s = context.l10n;
      final result = showInputPrompt(
        context,
        title: s.cloudTitle,
        action: s.save,
        fields: [
          PromptField('first', s.cloudCallback, secret: true),
          PromptField('second', s.cloudSecret, secret: true),
        ],
      );
      await tester.pumpAndSettle();
      final fields = find.byType(EditableText);
      expect(fields, findsNWidgets(2));
      for (final field in tester.widgetList<EditableText>(fields)) {
        expect(field.obscureText, isTrue);
        expect(field.enableSuggestions, isFalse);
        expect(field.autocorrect, isFalse);
        expect(field.textDirection, TextDirection.ltr);
      }
      await tester.enterText(fields.first, 'sample');
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        tester.widget<EditableText>(fields.last).focusNode.hasFocus,
        isTrue,
      );
      await tester.tap(find.text(s.cancel));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(find.byType(EditableText), findsNothing);
    },
  );

  testWidgets(
    'a single pending handoff protects the edit and permits correction',
    (tester) async {
      final context = await _mount(tester);
      final s = context.l10n;
      final attempts = <String>[];
      final first = Completer<void>();
      final result = showInputPrompt(
        context,
        title: s.title,
        action: s.save,
        fields: [PromptField('title', s.title, initial: 'Initial')],
        submit: (values) async {
          attempts.add(values.single);
          if (attempts.length == 1) await first.future;
        },
        errorText: (s, _) => s.syncConfigService,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(s.save));
      await tester.pump();
      expect(
        tester.widget<EditableText>(find.byType(EditableText)).readOnly,
        isTrue,
      );
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(attempts, ['Initial']);
      first.completeError(StateError('private-diagnostic'));
      await tester.pumpAndSettle();
      expect(find.textContaining('private-diagnostic'), findsNothing);
      final error = find.text(s.syncConfigService);
      expect(error, findsOneWidget);
      final announcements = find.ancestor(
        of: error,
        matching: find.byType(Semantics),
      );
      expect(
        tester
            .widgetList<Semantics>(announcements)
            .any((node) => node.properties.liveRegion == true),
        isTrue,
      );
      await tester.enterText(find.byType(EditableText), 'Corrected');
      await tester.tap(find.text(s.save));
      await tester.pumpAndSettle();
      expect(await result, ['Corrected']);
      expect(attempts, ['Initial', 'Corrected']);
      expect(tester.takeException(), isNull);
    },
  );
}
