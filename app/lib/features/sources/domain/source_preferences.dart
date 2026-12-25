import 'source.dart';

enum SourcePreferenceKind {
  group,
  toggle,
  text,
  choice,
  multi,
  slider,
  language,
  region,
  quality,
  server,
  login,
  secret,
}

typedef SourcePreferenceChoice = ({String key, String label});
typedef SourcePreference = ({
  String key,
  SourcePreferenceKind kind,
  String label,
  String? hint,
  List<String> values,
  List<SourcePreferenceChoice> choices,
  int? min,
  int? max,
  int? step,
  int? limit,
  bool requiredValue,
  bool visible,
  String? origin,
});
typedef SourcePreferences = ({
  int version,
  String revision,
  List<SourcePreference> items,
});

enum SourcePreferenceIssue { invalid, stale, unavailable }

final class SourcePreferenceFailure implements Exception {
  const SourcePreferenceFailure(this.issue, [this.cause]);
  final SourcePreferenceIssue issue;
  final Object? cause;
}

abstract interface class SourcePreferenceStore {
  /// Null is an explicit legacy declaration. A loading error never grants
  /// access to the raw key/value editor.
  Future<SourcePreferences?> sourcePreferences(Source source);

  /// The engine owns validation, defaults and conditional visibility. A write
  /// replaces the complete snapshot instead of patching individual controls.
  Future<SourcePreferences> editPreference(
    Source source, {
    required String revision,
    required String key,
    required List<String> values,
    required bool Function() approved,
  });
}
