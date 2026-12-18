/// Persistent translated text for a single chapter.
final class SavedTranslation {
  const SavedTranslation({
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    required this.sourceLang,
    required this.targetLang,
    required this.sourceHash,
    required this.text,
    required this.updatedAtMs,
  });

  final int bookId;
  final int chapterIndex;
  final String title;
  final String sourceLang;
  final String targetLang;
  final String sourceHash;
  final String text;
  final int updatedAtMs;

  Map<String, dynamic> toJson() => {
    'bookId': bookId,
    'chapterIndex': chapterIndex,
    'title': title,
    'sourceLang': sourceLang,
    'targetLang': targetLang,
    'sourceHash': sourceHash,
    'text': text,
    'updatedAtMs': updatedAtMs,
  };

  factory SavedTranslation.fromJson(Map<String, dynamic> json) =>
      SavedTranslation(
        bookId: (json['bookId'] as num).toInt(),
        chapterIndex: (json['chapterIndex'] as num).toInt(),
        title: json['title'] as String? ?? '',
        sourceLang: json['sourceLang'] as String? ?? 'auto',
        targetLang: json['targetLang'] as String? ?? '',
        sourceHash: json['sourceHash'] as String? ?? '',
        text: json['text'] as String,
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
}

final class SavedTranslationSummary {
  const SavedTranslationSummary({
    required this.bookId,
    required this.chapterIndex,
    required this.title,
    required this.sourceLang,
    required this.targetLang,
    required this.updatedAtMs,
    required this.charCount,
  });

  final int bookId;
  final int chapterIndex;
  final String title;
  final String sourceLang;
  final String targetLang;
  final int updatedAtMs;
  final int charCount;

  factory SavedTranslationSummary.fromJson(Map<String, dynamic> json) =>
      SavedTranslationSummary(
        bookId: (json['bookId'] as num).toInt(),
        chapterIndex: (json['chapterIndex'] as num).toInt(),
        title: json['title'] as String? ?? '',
        sourceLang: json['sourceLang'] as String? ?? 'auto',
        targetLang: json['targetLang'] as String? ?? '',
        updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
        charCount: (json['charCount'] as num?)?.toInt() ?? 0,
      );
}

abstract interface class SavedTranslationRepository {
  Future<SavedTranslation?> load(int bookId, int chapterIndex);
  Future<void> save(SavedTranslation translation);
  Future<List<SavedTranslationSummary>> list({int? bookId});
  Future<void> delete(int bookId, {int? chapterIndex});
}

/// Deterministic FNV-1a 64-bit hex fingerprint for chapter text (pure Dart, no
/// extra imports needed inside domain). Used to detect whether a chapter's
/// original text changed after a translation was saved.
String chapterTextHash(String text) {
  var h1 = 0x811c9dc5;
  var h2 = 0x9e3779b9;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    h1 = ((h1 ^ unit) * 0x01000193) & 0xffffffff;
    h2 = ((h2 ^ (unit + i)) * 0x01000193) & 0xffffffff;
  }
  return '${h1.toRadixString(16).padLeft(8, '0')}'
      '${h2.toRadixString(16).padLeft(8, '0')}'
      ':${text.length}';
}
