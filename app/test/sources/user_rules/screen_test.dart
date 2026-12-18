import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/features/sources/presentation/sources_page.dart';
import 'package:nextreader/features/sources/source_services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:nextreader/features/sources/presentation/user_sources/list.dart';
import 'package:nextreader/features/sources/domain/registry.dart';
import 'package:nextreader/features/sources/domain/author_sources.dart';
import 'package:nextreader/features/sources/data/rule_documents.dart';

import '../registry.dart' show MemoryStore;
import 'compatibility.dart' show example;

void main() {
  testWidgets(
    'guided entry and validation remain reachable at large text in RTL',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.4)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: child!,
            ),
          ),
          home: UserSourcesPage(
            editor: AuthorSources(
              SourceRegistry(MemoryStore()),
              const RuleDocuments(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> press(Finder target) async {
        await tester.ensureVisible(target.last);
        await tester.pumpAndSettle();
        await tester.tap(target.last);
        await tester.pumpAndSettle();
      }

      await press(find.textContaining('Create with Wizard'));
      await tester.enterText(
        find.byKey(const Key('source-input-sourceName')),
        'My collection',
      );
      await press(find.byKey(const Key('source-template')));
      await press(find.text('Madara Theme'));
      expect(find.text('My collection'), findsOneWidget);
      expect(find.text('Madara'), findsOneWidget);
      await press(find.byKey(const Key('source-template')));
      await press(find.text('WordPress Novel'));
      await press(find.text('Cancel'));
      expect(find.text('Madara'), findsOneWidget);
      await press(find.text('Next'));
      expect(find.text('div.row.c-tabs-item__content'), findsOneWidget);
      expect(find.byKey(const Key('source-input-searchList')), findsOneWidget);
      await press(find.byTooltip('Save'));
      expect(find.textContaining('Complete the required'), findsOneWidget);
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'IReader user source list, six-tab editor, validation, JSON, local switch and share on a narrow phone',
    (tester) async {
      tester.view.physicalSize = const Size(350, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add(
              (call.arguments as Map<Object?, Object?>)['text']! as String,
            );
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SourcesPage(discover: false, onSave: (_, _, _) async {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder.last);
        await tester.pumpAndSettle();
        await tester.tap(finder.last);
        await tester.pumpAndSettle();
      }

      Future<void> hit(String label) => tap(find.text(label));
      await hit('User Sources');
      expect(find.text('No User Sources'), findsOneWidget);
      await hit('Advanced');
      expect(find.text('Create Source'), findsOneWidget);
      await tap(find.byTooltip('Save'));
      expect(find.textContaining('Complete the required'), findsOneWidget);
      await tap(find.byTooltip('View/Import JSON'));
      await tester.enterText(
        find.byKey(const Key('source-json')),
        jsonEncode(example),
      );
      await hit('Import');
      expect(find.text('Shelf'), findsOneWidget);
      await hit('Search');
      expect(find.text('.name@text'), findsOneWidget);
      await hit('Chapters');
      expect(find.text('Reverse Chapter Order'), findsOneWidget);
      await hit('Content');
      expect(
        find.byWidgetPredicate(
          (w) => w is EditableText && w.controller.text == '.ad',
        ),
        findsOneWidget,
      );
      await hit('Explore');
      expect(find.text('.entry'), findsOneWidget);
      await tap(find.byTooltip('Save'));
      expect(sourceRegistry.userSources.single.enabled, isFalse);
      await tap(find.byType(Switch));
      expect(sourceRegistry.userSources.single.enabled, isTrue);
      await hit('Shelf');
      await tester.enterText(
        find.byKey(const Key('source-input-sourceName')),
        'Personal shelf',
      );
      await tap(find.byTooltip('Save'));
      expect(find.text('Personal shelf'), findsOneWidget);
      await tap(find.byTooltip('Share'));
      await hit('Copy URL');
      expect(copied.single, startsWith('ireader://source?data='));
      await hit('Close');
      await tap(find.byTooltip('Delete All Sources'));
      await hit('Cancel');
      expect(sourceRegistry.userSources, hasLength(1));
      await tap(find.byTooltip('Delete All Sources'));
      await hit('Delete');
      expect(sourceRegistry.userSources, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
