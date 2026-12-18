import 'package:flutter_test/flutter_test.dart';

import 'authoring.dart' as authoring;
import 'compatibility.dart' as compatibility;
import 'detection.dart' as detection;
import 'journey.dart' as journey;
import 'management.dart' as management;
import 'sharing.dart' as sharing;
import 'templates.dart' as templates;

void main() {
  test(
    'inspect inert HTML and detect only selectors within the active page',
    detection.main,
  );
  test(
    'IReader templates preserve site, CSS alternatives and fallback image selectors',
    templates.main,
  );
  test(
    'source form handles JSON, editing and export without changing link identities',
    authoring.main,
  );
  test(
    'save, replace and remove user rules atomically without changing repositories',
    management.main,
  );
  test(
    'custom selectors, covers and split chapters respect the granted site',
    journey.main,
  );
  test(
    'share the current rules as IReader JSON or a local source URI',
    sharing.main,
  );
  test(
    'user rules preserve IReader search, explore, language and enabled state',
    compatibility.main,
  );
}
