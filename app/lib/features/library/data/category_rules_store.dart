import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../domain/category_rules.dart';

/// Persists automatic category rules under `categoryRules.v1` in
/// SharedPreferences (backed by `preferences.json` on nextreader-server).
final class SharedPreferencesCategoryRulesStore implements CategoryRulesStore {
  SharedPreferencesCategoryRulesStore([this._preferences]);

  static const _key = 'categoryRules.v1';
  final SharedPreferences? _preferences;

  Future<SharedPreferences> _store() async =>
      _preferences ?? await SharedPreferences.getInstance();

  @override
  Future<List<CategoryAutoRule>> loadRules() async {
    try {
      final prefs = await _store();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [for (final item in decoded) ?CategoryAutoRule.fromJson(item)];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _write(List<CategoryAutoRule> rules) async {
    final prefs = await _store();
    await prefs.setString(
      _key,
      jsonEncode([for (final r in rules) r.toJson()]),
    );
  }

  @override
  Future<void> saveRule(CategoryAutoRule rule) async {
    final list = List<CategoryAutoRule>.of(await loadRules());
    final index = list.indexWhere((r) => r.id == rule.id);
    if (index >= 0) {
      list[index] = rule;
    } else {
      list.add(rule);
    }
    await _write(list);
  }

  @override
  Future<void> deleteRule(String id) async {
    final list = List<CategoryAutoRule>.of(await loadRules())
      ..removeWhere((r) => r.id == id);
    await _write(list);
  }

  @override
  Future<void> deleteForCategory(int categoryId) async {
    final list = List<CategoryAutoRule>.of(await loadRules())
      ..removeWhere((r) => r.categoryId == categoryId);
    await _write(list);
  }
}
