import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/quotes.dart';

/// Persists local favorite quotes under `SharedPreferences` (which syncs to
/// `<data-dir>/preferences.json` automatically on `nextreader-server`).
final class LocalQuoteStore implements QuoteRepository {
  static const storageKey = 'reading.quotes.v1';

  @override
  Future<List<SavedQuote>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List;
      final out = <SavedQuote>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final styleName = item['style'] as String?;
        final style = QuoteStyle.values.firstWhere(
          (s) => s.name == styleName,
          orElse: () => QuoteStyle.paper,
        );
        final quote = SavedQuote(
          id: (item['id'] as String?) ?? '',
          text: (item['text'] as String?) ?? '',
          bookTitle: (item['bookTitle'] as String?) ?? '',
          author: (item['author'] as String?) ?? '',
          chapterTitle: (item['chapterTitle'] as String?) ?? '',
          style: style,
          createdAtMs: (item['createdAtMs'] as num?)?.toInt() ?? 0,
        );
        quote.validate();
        out.add(quote);
      }
      out.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
      return out;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _persist(List<SavedQuote> quotes) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode([
      for (final q in quotes)
        {
          'id': q.id,
          'text': q.text,
          'bookTitle': q.bookTitle,
          'author': q.author,
          'chapterTitle': q.chapterTitle,
          'style': q.style.name,
          'createdAtMs': q.createdAtMs,
        },
    ]);
    await prefs.setString(storageKey, encoded);
  }

  @override
  Future<void> save(SavedQuote quote) async {
    quote.validate();
    final current = (await load()).toList();
    final index = current.indexWhere((q) => q.id == quote.id);
    if (index == -1) {
      if (current.length >= SavedQuote.maxQuotes) {
        throw const FormatException('Quote limit reached.');
      }
      current.insert(0, quote);
    } else {
      current[index] = quote;
    }
    await _persist(current);
  }

  @override
  Future<void> delete(String id) async {
    final current = (await load()).where((q) => q.id != id).toList();
    await _persist(current);
  }
}
