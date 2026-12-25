import 'package:flutter/foundation.dart' show kIsWeb;

import '../domain/translation_service.dart';

String translationKey(String value) {
  if (kIsWeb && value.isNotEmpty) {
    throw const TranslationFailure(TranslationIssue.credentials);
  }
  return value;
}

Future<T> translationCall<T>(
  String operation,
  Future<T> Function() call,
) async {
  try {
    return await call();
  } on TranslationFailure {
    rethrow;
  } catch (error, stack) {
    final code = error.toString();
    const prefix = 'translation.';
    final issue = code.startsWith(prefix)
        ? TranslationIssue.values.asNameMap()[code.substring(prefix.length)]
        : null;
    Error.throwWithStackTrace(
      TranslationFailure(
        issue ?? TranslationIssue.unavailable,
        error,
        operation,
      ),
      stack,
    );
  }
}
