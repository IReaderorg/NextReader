import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../domain/saved_translation.dart';

SavedTranslationRepository createSavedTranslationRepository() =>
    Platform.environment.containsKey('FLUTTER_TEST')
    ? MemorySavedTranslationRepository()
    : NativeSavedTranslationRepository();

final class MemorySavedTranslationRepository
    implements SavedTranslationRepository {
  final _store = <(int, int), SavedTranslation>{};

  @override
  Future<SavedTranslation?> load(int bookId, int chapterIndex) async =>
      _store[(bookId, chapterIndex)];

  @override
  Future<void> save(SavedTranslation translation) async {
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

final class NativeSavedTranslationRepository
    implements SavedTranslationRepository {
  NativeSavedTranslationRepository({
    Future<Directory> Function()? supportDirectory,
  }) : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirectory;
  static const _maxBytes = 2 * 1024 * 1024 + 16 * 1024;

  Future<Directory> _root() async =>
      Directory(path.join((await _supportDirectory()).path, 'translations'));

  Future<File> _file(int bookId, int chapterIndex) async =>
      File(path.join((await _root()).path, '$bookId', '$chapterIndex.json'));

  @override
  Future<SavedTranslation?> load(int bookId, int chapterIndex) async {
    final file = await _file(bookId, chapterIndex);
    if (!await file.exists()) return null;
    final len = await file.length();
    if (len > _maxBytes) return null;
    try {
      final raw = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return SavedTranslation.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> save(SavedTranslation translation) async {
    final encoded = utf8.encode(jsonEncode(translation.toJson()));
    if (encoded.length > _maxBytes) {
      throw const FormatException('Saved translation exceeds size limit.');
    }
    final target = await _file(translation.bookId, translation.chapterIndex);
    await target.parent.create(recursive: true);
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsBytes(encoded, flush: true);
    await tmp.rename(target.path);
  }

  @override
  Future<List<SavedTranslationSummary>> list({int? bookId}) async {
    final root = await _root();
    if (!await root.exists()) return const [];
    final dirs = <Directory>[];
    if (bookId != null) {
      final dir = Directory(path.join(root.path, '$bookId'));
      if (await dir.exists()) dirs.add(dir);
    } else {
      await for (final entity in root.list()) {
        if (entity is Directory) dirs.add(entity);
      }
    }
    final items = <SavedTranslationSummary>[];
    for (final dir in dirs) {
      await for (final entity in dir.list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        try {
          if (await entity.length() > _maxBytes) continue;
          final raw =
              jsonDecode(await entity.readAsString()) as Map<String, dynamic>;
          final entry = SavedTranslation.fromJson(raw);
          items.add(
            SavedTranslationSummary(
              bookId: entry.bookId,
              chapterIndex: entry.chapterIndex,
              title: entry.title,
              sourceLang: entry.sourceLang,
              targetLang: entry.targetLang,
              updatedAtMs: entry.updatedAtMs,
              charCount: entry.text.length,
            ),
          );
        } catch (_) {
          // Skip malformed entries rather than breaking the whole list.
        }
      }
    }
    items.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return items;
  }

  @override
  Future<void> delete(int bookId, {int? chapterIndex}) async {
    if (chapterIndex != null) {
      final file = await _file(bookId, chapterIndex);
      if (await file.exists()) await file.delete();
    } else {
      final dir = Directory(path.join((await _root()).path, '$bookId'));
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }
}
