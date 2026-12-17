import 'package:flutter_test/flutter_test.dart';
import 'package:nextreader/preview.dart';

import '../support/shelf_case.dart';

void main() {
  test(
    'preview supports the same atomic shelf actions as the native app',
    () async {
      final library = PreviewLibrary();
      await verifyShelf(library, library);
    },
  );
}
