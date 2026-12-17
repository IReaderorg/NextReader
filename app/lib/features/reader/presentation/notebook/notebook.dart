import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../design/chapter_body.dart';
import '../../../../design/controls.dart';
import '../../../../design/theme.dart';
import '../../../../l10n/app_strings.dart';
import '../../../library/domain/notebook.dart';
import 'anchors.dart';

export 'anchors.dart' show NotebookTarget;

part 'body.dart';
part 'editor.dart';
part 'page.dart';

final _changes = ValueNotifier<({int bookId, int index, int revision})>((
  bookId: -1,
  index: -1,
  revision: 0,
));

void _changed(int bookId, int index) {
  _changes.value = (
    bookId: bookId,
    index: index,
    revision: _changes.value.revision + 1,
  );
}

bool _within(String value, int bytes) =>
    value.length <= bytes &&
    !value.contains('\u0000') &&
    utf8.encode(value).length <= bytes;
