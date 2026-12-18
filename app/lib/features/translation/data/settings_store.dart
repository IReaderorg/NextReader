import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/reading_rules.dart';
import '../domain/translation_settings.dart';

/// One writer and one versioned value prevent overlapping form submissions
/// from discarding edits. The schema has no field for keys or chapter text.
final class SettingsStore implements TranslationRepository {
  SettingsStore({this.onChanged});

  static const key = 'translation.settings.v1';
  final void Function()? onChanged;
  Future<void>? _writes;
  TranslationSettings? _cached;

  @override
  Future<TranslationSettings> load() async {
    final active = _writes;
    if (active != null) await active;
    return _read();
  }

  Future<TranslationSettings> _read() async {
    if (_cached case final settings?) return settings;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.get(key);
    if (raw == null) {
      return _cached = TranslationSettings(ReadingRules([]), null);
    }
    if (raw is! String || raw.length > _maximumSize) {
      throw const FormatException();
    }
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final entries = data['rules'] as List;
      if (data['version'] != 1 || entries.length > ReadingRules.maxRules) {
        throw const FormatException();
      }
      final rules = ReadingRules(
        entries.map((item) {
          final rule = item as Map<String, dynamic>;
          return TextRule(
            id: rule['id'] as String,
            kind: RuleKind.values.byName(rule['kind'] as String),
            source: rule['source'] as String,
            target: rule['target'] as String,
            enabled: rule['enabled'] as bool,
            matchCase: rule['matchCase'] as bool,
            isRegex: (rule['isRegex'] as bool?) ?? false,
            bookId: rule['book'] as int?,
            type: TermType.values.byName(rule['type'] as String),
            note: rule['note'] as String,
          );
        }),
      );
      final address = data['endpoint'] as String?;
      final providerRaw = data['provider'] as String?;
      final provider = providerRaw == null
          ? TranslationProviderKind.libreTranslate
          : TranslationProviderKind.values.byName(providerRaw);
      final server = address == null
          ? null
          : TranslationServer.parse(
              address,
              source: data['source'] as String,
              target: data['target'] as String,
              provider: provider,
              model: (data['model'] as String?) ?? '',
              prompt: (data['prompt'] as String?) ?? '',
            );
      return _cached = TranslationSettings(rules, server);
    } catch (_) {
      throw const FormatException('Unreadable translation settings.');
    }
  }

  static const _maximumSize = 1000000;

  @override
  Future<void> editRules(ReadingRules Function(ReadingRules) change) => _write(
    (previous) => TranslationSettings(change(previous.rules), previous.server),
  );

  @override
  Future<void> setServer(TranslationServer? server) =>
      _write((previous) => TranslationSettings(previous.rules, server));

  @override
  Future<void> reset() => _write(null);

  Future<void> _write(
    TranslationSettings Function(TranslationSettings)? change,
  ) {
    final pending = (_writes ?? Future<void>.value()).then((_) async {
      final prefs = await SharedPreferences.getInstance();
      if (change == null) {
        if (!await prefs.remove(key)) {
          throw StateError('Unable to reset settings.');
        }
        _cached = null;
      } else {
        final next = change(await _read());
        final encoded = jsonEncode({
          'version': 1,
          if (next.server case final server?) ...{
            'endpoint': server.endpoint.toString(),
            'source': server.source,
            'target': server.target,
            'provider': server.provider.name,
            if (server.model.isNotEmpty) 'model': server.model,
            if (server.prompt.isNotEmpty) 'prompt': server.prompt,
          },
          'rules': [
            for (final item in next.rules.entries)
              {
                'id': item.id,
                'kind': item.kind.name,
                'source': item.source,
                'target': item.target,
                'enabled': item.enabled,
                'matchCase': item.matchCase,
                if (item.isRegex) 'isRegex': true,
                'book': item.bookId,
                'type': item.type.name,
                'note': item.note,
              },
          ],
        });
        if (encoded.length > _maximumSize) {
          throw const FormatException('These rules are too large to save.');
        }
        if (!await prefs.setString(key, encoded)) {
          throw StateError('Unable to save settings.');
        }
        _cached = next;
      }
      onChanged?.call();
    });
    final completed = pending.catchError((Object _) {});
    _writes = completed;
    completed.then((_) {
      if (identical(completed, _writes)) _writes = null;
    });
    return pending;
  }
}
