import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

import '../../../bridge/api_client.dart' as api;
import '../../../bridge/engine.dart';
import '../../../bridge/platform_paths.dart';
import '../../../bridge/wire.dart' as wire;
import '../domain/saved_translation.dart';

SavedTranslationRepository createSavedTranslationRepository() =>
    !kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')
    ? MemorySavedTranslationRepository()
    : EngineSavedTranslationRepository();

/// Native and web use the same library database and chapter matching policy.
final class EngineSavedTranslationRepository
    implements SavedTranslationRepository {
  EngineSavedTranslationRepository({this.database});
  final String? database;
  String? _location;

  Future<String> get _db async {
    await ensureEngine();
    return _location ??= database ?? await libraryDatabasePath();
  }

  @override
  Future<SavedTranslation?> load(
    int bookId,
    int chapterIndex, {
    bool matching = true,
  }) async {
    final entry = await api.translationGet(
      db: await _db,
      bookId: bookId,
      chapterIndex: chapterIndex,
      matching: matching,
    );
    if (entry == null) return null;
    return SavedTranslation(
      bookId: entry.bookId,
      chapterIndex: entry.chapterIndex,
      title: entry.title,
      sourceLang: entry.sourceLang,
      targetLang: entry.targetLang,
      sourceHash: entry.sourceHash,
      text: entry.text,
      updatedAtMs: entry.updatedAtMs,
    );
  }

  @override
  Future<void> save(
    SavedTranslation translation, {
    required String original,
  }) async => api.translationSave(
    db: await _db,
    entry: wire.TranslationRecord(
      bookId: translation.bookId,
      chapterIndex: translation.chapterIndex,
      title: translation.title,
      sourceLang: translation.sourceLang,
      targetLang: translation.targetLang,
      sourceHash: '',
      text: translation.text,
      updatedAtMs: translation.updatedAtMs,
    ),
    original: original,
  );

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async {
    final entries = await api.translationList(db: await _db, bookId: bookId);
    return [
      for (final entry in entries)
        SavedTranslationSummary(
          bookId: entry.bookId,
          chapterIndex: entry.chapterIndex,
          title: entry.title,
          sourceLang: entry.sourceLang,
          targetLang: entry.targetLang,
          updatedAtMs: entry.updatedAtMs,
          charCount: entry.charCount,
        ),
    ];
  }

  @override
  Future<void> delete(int bookId, {int? chapterIndex}) async =>
      api.translationDelete(
        db: await _db,
        bookId: bookId,
        chapterIndex: chapterIndex,
      );
}

/// Preview and test fixture. Production always uses the library engine.
class MemorySavedTranslationRepository implements SavedTranslationRepository {
  final _store = <(int, int), SavedTranslation>{};

  @override
  Future<SavedTranslation?> load(
    int bookId,
    int chapterIndex, {
    bool matching = true,
  }) async => _store[(bookId, chapterIndex)];

  @override
  Future<void> save(
    SavedTranslation translation, {
    required String original,
  }) async {
    _store[(translation.bookId, translation.chapterIndex)] = translation;
  }

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async {
    final items = [
      for (final entry in _store.values)
        if (bookId == null || entry.bookId == bookId)
          SavedTranslationSummary(
            bookId: entry.bookId,
            chapterIndex: entry.chapterIndex,
            title: entry.title,
            sourceLang: entry.sourceLang,
            targetLang: entry.targetLang,
            updatedAtMs: entry.updatedAtMs,
            charCount: entry.text.length,
          ),
    ];
    items.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items;
  }

  @override
  Future<void> delete(int bookId, {int? chapterIndex}) async {
    if (chapterIndex != null) {
      _store.remove((bookId, chapterIndex));
    } else {
      _store.removeWhere((key, _) => key.$1 == bookId);
    }
  }
}
