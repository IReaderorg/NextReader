import 'author_sources.dart';

/// A proposal only. Callers must explicitly choose fields before applying them.
typedef RuleSuggestion = ({String value, int count, String sample});
typedef RuleSuggestions = Map<RuleInput, RuleSuggestion>;
const inspectionBytes = 1024 * 1024;
