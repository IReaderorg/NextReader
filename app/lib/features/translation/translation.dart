import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import 'data/libre_translate.dart';
import 'data/settings_store.dart';
import 'domain/translation_job.dart';
import 'domain/reading_rules.dart';
import 'presentation/settings_page.dart';
import 'presentation/translation_sheet.dart';

final _revision = ValueNotifier<int>(0);
final _settings = SettingsStore(onChanged: () => _revision.value++);

Listenable get readingRulesChanged => _revision;

Future<void> showTranslationSettings(
  BuildContext context, {
  int? bookId,
  String? bookTitle,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => TranslationSettingsPage(
      repository: _settings,
      bookId: bookId,
      bookTitle: bookTitle,
    ),
  ),
);

/// A failed preference read or excessive substitution must never hide a book.
Future<String> applyReadingRules({
  required int bookId,
  required String text,
}) async {
  try {
    return await _prepare((await _settings.load()).rules, bookId, text);
  } catch (_) {
    return text;
  }
}

Future<String> _prepare(ReadingRules rules, int bookId, String text) async {
  if (!rules.hasRulesFor(bookId)) return text;
  String transform() => rules.apply(text, bookId: bookId);
  return !kIsWeb && text.length * rules.entries.length > 4096
      ? Isolate.run(transform)
      : transform();
}

Future<String?> showChapterTranslation(
  BuildContext context, {
  required int bookId,
  required String title,
  required String text,
}) async {
  if (kIsWeb) {
    notify(context, 'Open the Android or Windows app to translate a chapter.');
    return null;
  }
  return sheet<String>(
    context,
    TranslationSheet(
      repository: _settings,
      provider: LibreTranslate(),
      prepare: PrepareTranslation((task) => Isolate.run(task)),
      bookId: bookId,
      title: title,
      text: text,
    ),
  );
}
