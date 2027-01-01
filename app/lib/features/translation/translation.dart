import 'package:material_ui/material_ui.dart';

import '../../app_services.dart';
import '../../design/chapter_body.dart';
import '../../design/controls.dart';
import '../../l10n/app_strings.dart';
import 'data/saved_translations_store.dart';
import 'data/translation_key_store.dart';
import '../storage/storage_scope.dart';
import 'data/settings_store.dart';
import 'data/shared_translations.dart';
import 'data/translation_service.dart';
import 'domain/reading_rules.dart';
import 'domain/shared_translation.dart';
import 'domain/saved_translation.dart';
import 'domain/translation_keys.dart';
import 'presentation/catalog_translation.dart';
import 'presentation/editors.dart' show showGlossaryDraft;
import 'presentation/saved_translations_page.dart';
import 'presentation/settings_page.dart';
import 'presentation/translation_sheet.dart';
import 'presentation/reader_translation_controls.dart';
import 'presentation/shared_chapter.dart';
import 'presentation/subtitle_translation.dart';

export 'data/translation_service.dart' show translationService;
export 'presentation/catalog_translation.dart'
    show catalogSession, CatalogTranslationStatus;
export 'presentation/subtitle_translation.dart' show SubtitleTranslationSession;

final _revision = ValueNotifier<int>(0);
bool _translationKeysWired = false;
void _ensureTranslationKeys() {
  if (_translationKeysWired) return;
  _translationKeysWired = true;
  TranslationKeys.register(PlatformTranslationKeyStore());
}

final _settings = createReadingSettings(() {
  _ensureTranslationKeys();
  catalogSession.value?.close();
  _revision.value++;
});
final SavedTranslationRepository savedTranslations =
    createSavedTranslationRepository();

Listenable get readingRulesChanged => _revision;

Future<SubtitleTranslationSession?> approveSubtitleTranslation(
  BuildContext context,
) {
  _ensureTranslationKeys();
  return reviewSubtitleTranslation(
    context,
    service: translationService,
    repository: _settings,
    changes: _revision,
    configure: () => showTranslationSettings(context),
  );
}

Widget readerTranslationControls() {
  _ensureTranslationKeys();
  return ReaderTranslationControls(repository: _settings, changes: _revision);
}

SharedTranslations _shared(BuildContext context) => EngineSharedTranslations(
  AppServicesScope.maybeOf(context)?.syncConfig ?? syncConfigStore,
);

Future<String?> showCommunityTranslation(
  BuildContext context, {
  required int bookId,
  required int chapterIndex,
}) async {
  final language = Localizations.localeOf(context).languageCode;
  final choice = await openSharedChapter(
    context,
    repository: _shared(context),
    bookId: bookId,
    chapterIndex: chapterIndex,
    language: language,
  );
  return choice?.text;
}

Future<void> showReaderGlossaryDraft(
  BuildContext context, {
  required int bookId,
  required String bookTitle,
  required String term,
  required bool Function() current,
}) => showGlossaryDraft(
  context,
  repository: _settings,
  bookId: bookId,
  bookTitle: bookTitle,
  term: term,
  current: current,
);

Future<void> showTranslationSettings(
  BuildContext context, {
  int? bookId,
  String? bookTitle,
}) {
  _ensureTranslationKeys();
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => TranslationSettingsPage(
        repository: _settings,
        shared: _shared(context),
        savedRepository: savedTranslations,
        service: translationService,
        bookId: bookId,
        bookTitle: bookTitle,
      ),
    ),
  );
}

Future<void> showReadingRuleEditor(
  BuildContext context, {
  required int bookId,
  required String bookTitle,
  required bool glossary,
}) async {
  final ReadingRules rules;
  try {
    rules = (await _settings.load()).rules;
  } catch (_) {
    if (context.mounted) notify(context, context.l10n.readingRuleLoadFailed);
    return;
  }
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ReadingRuleList(
        repository: _settings,
        rules: rules,
        kind: glossary ? RuleKind.glossary : RuleKind.replacement,
        bookId: bookId,
        bookTitle: bookTitle,
      ),
    ),
  );
}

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

Future<void> showSavedTranslations(BuildContext context, {int? bookId}) {
  _ensureTranslationKeys();
  return Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => SavedTranslationsPage(
        repository: _settings,
        savedRepository: savedTranslations,
        service: translationService,
        bookId: bookId,
      ),
    ),
  );
}

Future<int> showBatchChapterTranslation(
  BuildContext context, {
  required int bookId,
  required List<int> chapterIndices,
}) async {
  _ensureTranslationKeys();
  if (chapterIndices.isEmpty) return 0;
  final receipt = await sheet<TranslationReceipt>(
    context,
    TranslationSheet(
      repository: _settings,
      service: translationService,
      bookId: bookId,
      chapterIndices: chapterIndices,
      reading: ReadingScope.maybeOf(context),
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
  VoidCallback? onPreview,
}) async {
  _ensureTranslationKeys();
  final reading = ReadingScope.maybeOf(context);
  final options = reading?.sharedTranslation;
  if (chapterIndex != null &&
      options?.askCommunityFirst == true &&
      reading?.incognito != true) {
    final language = Localizations.localeOf(context).languageCode;
    final choice = await openSharedChapter(
      context,
      repository: _shared(context),
      bookId: bookId,
      chapterIndex: chapterIndex,
      language: language,
      offerProvider: true,
    );
    if (!context.mounted || choice == null || !choice.provider) {
      return choice?.text;
    }
  }
  bool? savedWithChat;
  final receipt = await sheet<TranslationReceipt>(
    context,
    TranslationSheet(
      repository: _settings,
      service: translationService,
      bookId: bookId,
      chapterIndices: [?chapterIndex],
      onSaved: (chat) => savedWithChat = chat,
      onPreview: onPreview,
      publication:
          chapterIndex != null &&
              options?.autoShare == true &&
              options!.contributor.trim().isNotEmpty &&
              reading?.incognito == false
          ? _shared(context)
          : null,
      reading: reading,
      title: title,
      text: text,
    ),
  );
  if (receipt != null && receipt.queued > 0 && context.mounted) {
    notify(context, context.l10n.readingRuleQueued(receipt.queued));
  }
  if (context.mounted &&
      chapterIndex != null &&
      savedWithChat != null &&
      receipt?.text != null &&
      options != null &&
      options.offerContribution &&
      identical(options, reading?.sharedTranslation) &&
      (!options.aiOnly || savedWithChat == true) &&
      reading?.incognito != true) {
    final s = context.l10n;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(s.sharingOfferQuestion),
        action: SnackBarAction(
          label: s.share,
          onPressed: () {
            if (context.mounted && ModalRoute.of(context)?.isCurrent == true) {
              showCommunityTranslation(
                context,
                bookId: bookId,
                chapterIndex: chapterIndex,
              );
            }
          },
        ),
      ),
    );
  }
  return receipt?.text;
}
