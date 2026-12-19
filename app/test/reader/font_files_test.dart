import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/reader/domain/reader_font.dart';

import 'session_checks.dart' show exerciseFontSession;

void main() {
  test(
    'font storage commits, rollback and restart use a single validated choice',
    exerciseFontSession,
  );
  test('invalid selection metadata never becomes a family or file name', () {
    final record = {'name': 'Lora', 'size': 120, 'digest': 'b' * 64};
    final valid = ReaderFont.restore(record)!;
    expect(ReaderFont.restore(valid.encode())?.family, valid.family);
    for (final bad in [
      {...record, 'digest': '../a'},
      {...record, 'name': 'a/b'},
      {...record, 'name': '\u202eb'},
      {...record, 'name': 'a' * 97},
      {...record, 'size': ReaderFont.maxBytes + 1},
    ]) {
      expect(ReaderFont.restore(bad), isNull);
    }
  });
}
