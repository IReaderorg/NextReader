import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Enforce the direction of direct imports at feature boundaries.
bool violates(String file, String target) {
  if (file.contains('/domain/')) {
    if (target.startsWith('dart:')) {
      return const ['dart:ui', 'dart:io', 'dart:ffi'].contains(target);
    }
    return !target.contains('/domain/');
  }
  if (file.contains('/presentation/')) {
    return target.contains('/data/') ||
        target.contains('/bridge/') ||
        [
          'package:http/',
          'package:file_picker/',
          'package:shared_preferences/',
          'package:flutter_rust_bridge/',
        ].any(target.startsWith);
  }
  return file.contains('/data/') && target.contains('/presentation/');
}

void main() {
  test('the guard rejects platform and storage leaks', () {
    expect(
      violates('/library/domain/book.dart', 'package:flutter/widgets.dart'),
      isTrue,
    );
    expect(
      violates('/library/presentation/page.dart', '/library/data/store.dart'),
      isTrue,
    );
    expect(
      violates('/library/domain/use_case.dart', '/library/domain/book.dart'),
      isFalse,
    );
  });

  test('features keep dependencies pointing toward their domains', () {
    final dependencies = RegExp(
      r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]''',
      multiLine: true,
    );
    final violations = <String>[];
    for (final file in Directory(
      'lib/features',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      for (final match in dependencies.allMatches(file.readAsStringSync())) {
        final ref = file.absolute.uri.resolve(match[1]!).toString();
        if (violates(file.uri.path, ref)) {
          violations.add('${file.path} imports ${match[1]}');
        }
      }
    }
    expect(violations, isEmpty);
  });
  test('the Rust domain cannot depend on adapters', () {
    final dependencies = RegExp(
      r'\b(crate::(data|api|frb_generated)|rusqlite|flutter_rust_bridge|std::(fs|net))\b',
    );
    for (final file in Directory(
      '../engine/src/domain',
    ).listSync(recursive: true).whereType<File>()) {
      if (file.path.endsWith('.rs')) {
        expect(
          dependencies.hasMatch(file.readAsStringSync()),
          isFalse,
          reason: file.path,
        );
      }
    }
  });
}
