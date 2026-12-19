import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../l10n/app_strings.dart';
import 'data/saved_translations_store.dart';
import 'data/settings_store.dart';
import 'data/translation_service.dart';
import 'domain/saved_translation.dart';
import 'presentation/saved_translations_page.dart';
import 'presentation/settings_page.dart';
import 'presentation/translation_sheet.dart';

export 'data/translation_service.dart' show translationService;

final _revision = ValueNotifier<int>(0);
final _settings = createReadingSettings(() => _revision.value++);
final SavedTranslationRepository savedTranslations =
    createSavedTranslationRepository();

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
      service: translationService,
      bookId: bookId,
      bookTitle: bookTitle,
    ),
  ),
);

/// Rule failures must never hide an offline book or interrupt playback.
Future<String> applyReadingRules({
  required int bookId,
  required String text,
}) async {
  try {
    return await _settings.prepareText(bookId, text, glossary: false);
  } catch (_) {
    return text;
  }
}

Future<void> showSavedTranslations(BuildContext context, {int? bookId}) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SavedTranslationsPage(
          repository: _settings,
          savedRepository: savedTranslations,
          service: translationService,
          bookId: bookId,
        ),
      ),
    );

Future<int> showBatchChapterTranslation(
  BuildContext context, {
  required int bookId,
  required List<int> chapterIndices,
}) async {
  if (chapterIndices.isEmpty) return 0;
  final receipt = await sheet<TranslationReceipt>(
    context,
    TranslationSheet(
      repository: _settings,
      service: translationService,
      bookId: bookId,
      chapterIndices: chapterIndices,
    ),
  );
  return receipt?.queued ?? 0;
}

Future<String?> showChapterTranslation(
  BuildContext context, {
  required int bookId,
  required String title,
  required String text,
  int? chapterIndex,
}) async {
  final receipt = await sheet<TranslationReceipt>(
    context,
    TranslationSheet(
      repository: _settings,
      service: translationService,
      bookId: bookId,
      chapterIndices: [?chapterIndex],
      title: title,
      text: text,
    ),
  );
  if (receipt != null && receipt.queued > 0 && context.mounted) {
    notify(context, context.l10n.readingRuleQueued(receipt.queued));
  }
  return receipt?.text;
}
