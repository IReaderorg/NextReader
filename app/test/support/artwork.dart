import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Match book bytes independently of other images in the surrounding UI.
Finder bookImages({bool skipOffstage = true}) => find.byWidgetPredicate(
  (widget) =>
      widget is Image &&
      widget.image is ResizeImage &&
      (widget.image as ResizeImage).imageProvider is MemoryImage,
  description: 'book image',
  skipOffstage: skipOffstage,
);
