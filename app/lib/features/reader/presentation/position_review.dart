import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import '../../library/domain/library.dart';

/// Dismissing this dialog keeps the reader and its unsaved location open.
enum PositionDecision { leave, save }

Future<PositionDecision?> reviewPosition(
  BuildContext context, {
  required ReaderPosition? other,
  required int index,
  required double fraction,
}) => showDialog<PositionDecision>(
  context: context,
  builder: (context) {
    final labels = context.l10n;
    final here = (fraction * 100).round();
    return AlertDialog(
      scrollable: true,
      title: Text(
        other == null
            ? labels.readerSaveProgressFailed
            : labels.readerChoosePosition,
      ),
      content: Text(
        other == null
            ? labels.readerRetryPosition(index + 1, here)
            : labels.readerComparePosition(
                other.chapter + 1,
                (other.progress * 100).round(),
                index + 1,
                here,
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(labels.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, PositionDecision.leave),
          child: Text(
            other == null ? labels.readerLeaveUnsaved : labels.readerKeepSaved,
          ),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, PositionDecision.save),
          child: Text(other == null ? labels.retry : labels.readerUseCurrent),
        ),
      ],
    );
  },
);
