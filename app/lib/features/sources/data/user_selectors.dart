import 'package:html/dom.dart';

/// IReader templates use comma-separated selectors, with a terminal literal
/// contains filter in two fields. Never evaluate a user-supplied expression.
Iterable<({String selector, String? text})> userSelectors(String value) sync* {
  final parts = value.split(',');
  if (parts.length > 6) throw const FormatException();
  for (final part in parts) {
    final trimmed = part.trim();
    final filter = RegExp(r'^(.+):contains\(([^(),]{1,60})\)$')
        .firstMatch(trimmed);
    yield (selector: filter?.group(1) ?? trimmed, text: filter?.group(2));
  }
}

Iterable<Element> userMatches(Document doc, String value) sync* {
  for (final part in userSelectors(value)) {
    for (final element in doc.querySelectorAll(part.selector)) {
      if (part.text == null || element.text.contains(part.text!)) yield element;
    }
  }
}
