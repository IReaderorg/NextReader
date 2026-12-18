import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import 'data/saved_translations_store.dart';
import 'data/settings_store.dart';
import 'data/translation_providers.dart';
import 'domain/reading_rules.dart';
import 'domain/saved_translation.dart';
import 'domain/translation_job.dart';
import 'domain/translation_queue.dart';
import 'presentation/saved_translations_page.dart';
import 'presentation/settings_page.dart';
import 'presentation/translation_sheet.dart';

final _revision = ValueNotifier<int>(0);
final _settings = SettingsStore(onChanged: () => _revision.value++);
final SavedTranslationRepository savedTranslations =
    createSavedTranslationRepository();

PrepareTranslation _prepareRunner() => PrepareTranslation(
  kIsWeb ? (task) => Future.sync(task) : (task) => Isolate.run(task),
);

final TranslationQueue translationQueue = TranslationQueue(
  settingsRepository: _settings,
  savedRepository: savedTranslations,
  provider: MultiTranslationProvider(),
  prepare: _prepareRunner(),
);

Listenable get readingRulesChanged => _revision;

Future<void> showTranslationSettings(
  BuildContext context, {
  int? bookId,
  String? bookTitle,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => TranslationSettingsPage(
      repository: _settings,
      savedRepository: savedTranslations,
      queue: translationQueue,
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

/// Loads a previously saved translation if its stored original-text fingerprint
/// still matches [originalText]. Returns `null` on miss or error.
Future<String?> loadSavedTranslation({
  required int bookId,
  required int chapterIndex,
  required String originalText,
}) async {
  try {
    final saved = await savedTranslations.load(bookId, chapterIndex);
    if (saved == null) return null;
    if (saved.sourceHash.isNotEmpty &&
        saved.sourceHash != chapterTextHash(originalText)) {
      return null;
    }
    return saved.text;
  } catch (_) {
    return null;
  }
}

Future<void> deleteSavedTranslation({
  required int bookId,
  required int chapterIndex,
}) async {
  try {
    await savedTranslations.delete(bookId, chapterIndex: chapterIndex);
  } catch (_) {
    // Deleting a cached translation must never disrupt reading.
  }
}

Future<void> showSavedTranslations(BuildContext context, {int? bookId}) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SavedTranslationsPage(
          savedRepository: savedTranslations,
          queue: translationQueue,
          bookId: bookId,
        ),
      ),
    );

Future<bool> showBatchChapterTranslation(
  BuildContext context, {
  required int bookId,
  required List<({int index, String title, String text})> chapters,
}) async {
  if (chapters.isEmpty) return false;
  final approval = await sheet<({bool useGlossary, String apiKey})>(
    context,
    BatchTranslationSheet(
      repository: _settings,
      bookId: bookId,
      chapterCount: chapters.length,
    ),
  );
  if (approval == null) return false;
  for (final chapter in chapters) {
    translationQueue.enqueue(
      bookId: bookId,
      chapterIndex: chapter.index,
      title: chapter.title,
      text: chapter.text,
      useGlossary: approval.useGlossary,
      apiKey: approval.apiKey,
    );
  }
  return true;
}

Future<String?> showChapterTranslation(
  BuildContext context, {
  required int bookId,
  required String title,
  required String text,
  int? chapterIndex,
}) async {
  final result = await sheet<String>(
    context,
    TranslationSheet(
      repository: _settings,
      provider: MultiTranslationProvider(),
      prepare: _prepareRunner(),
      bookId: bookId,
      title: title,
      text: text,
      onQueue: chapterIndex == null
          ? null
          : ({required bool useGlossary, required String apiKey}) {
              translationQueue.enqueue(
                bookId: bookId,
                chapterIndex: chapterIndex,
                title: title,
                text: text,
                useGlossary: useGlossary,
                apiKey: apiKey,
              );
            },
    ),
  );
  if (result != null && chapterIndex != null) {
    try {
      final server = (await _settings.load()).server;
      await savedTranslations.save(
        SavedTranslation(
          bookId: bookId,
          chapterIndex: chapterIndex,
          title: title,
          sourceLang: server?.source ?? 'auto',
          targetLang: server?.target ?? '',
          sourceHash: chapterTextHash(text),
          text: result,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    } catch (_) {
      // Keep the freshly translated text visible even if saving fails.
    }
  }
  return result;
}
