import 'package:flutter_test/flutter_test.dart';

import 'blob_checks.dart' show verifyManagedFiles;
import 'font_checks.dart' show verifyBundledExamples;

import 'session_checks.dart' show exerciseFontSession;

void main() {
  test(
    'font storage commits, rollback and restart use a single validated choice',
    exerciseFontSession,
  );
  test(
    'only complete, validated and owned records can be published or collected',
    verifyManagedFiles,
  );
  test(
    'validates bundled SFNT fonts and rejects damaged directories or tables',
    verifyBundledExamples,
  );
}
