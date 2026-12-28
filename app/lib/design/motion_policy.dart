import 'package:material_ui/material_ui.dart';

import 'chapter_body.dart';

/// A non-opaque route can leave the underlying page's tickers enabled.
/// Don't run decorative transitions behind a picker or dialog.
bool activeMotion(BuildContext context, {bool loading = false}) {
  if (MediaQuery.disableAnimationsOf(context) ||
      !TickerMode.valuesOf(context).enabled ||
      ModalRoute.isCurrentOf(context) == false) {
    return false;
  }
  final preferences = ReadingScope.maybeOf(context);
  return loading
      ? preferences?.staticLoading != true
      : preferences?.reduceMotion != true;
}
