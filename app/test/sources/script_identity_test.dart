import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/features/sources/domain/source.dart';

void main() {
  test(
    'approved module identity pins the hash and normalized public sites',
    () {
      final original = ['https://books.example.org'];
      ScriptIdentity identity(String hash, List<String> sites) =>
          ScriptIdentity(
            sha256: hash,
            size: 20,
            url: Uri.parse('https://repo.example.org/one.js'),
            origins: sites,
          );
      final pinned = identity('a' * 64, original);
      original.clear();
      expect(pinned.origins, ['https://books.example.org']);
      expect(() => pinned.origins.clear(), throwsUnsupportedError);
      expect(() => identity('abcd', pinned.origins), throwsFormatException);
      for (final origin in [
        'https://localhost',
        'http://example.org',
        'https://user@site.example.org',
        'https://site.example.org/redirect',
        'https://127.0.0.1',
      ]) {
        expect(
          () => identity('b' * 64, [origin]),
          throwsFormatException,
          reason: origin,
        );
      }
      expect(() => identity('b' * 64, []), throwsFormatException);
    },
  );
}
