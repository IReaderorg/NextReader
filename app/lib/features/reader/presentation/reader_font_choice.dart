import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../l10n/app_strings.dart';
import '../domain/reader_font.dart';
import '../domain/reader_fonts.dart';

class ReaderFontChoice extends StatelessWidget {
  const ReaderFontChoice({super.key, required this.fonts, this.onImported});
  final VoidCallback? onImported;
  final ReaderFonts fonts;

  String _limits(BuildContext context) =>
      context.l10n.readerFontFormats(ReaderFont.maxBytes >> 20);

  Future<void> _pick(BuildContext context) async {
    try {
      if (await fonts.choose() && context.mounted) {
        onImported?.call();
        notify(context, context.l10n.fontImportedSuccessfully);
      }
    } on ReaderFontFailure {
      if (context.mounted) {
        notify(context, context.l10n.failedToLoadFont(_limits(context)));
      }
    }
  }

  /// Older single-file selections require confirmation before replacement.
  static Future<bool> confirmRemoval(
    BuildContext context,
    ReaderFonts fonts,
    ReaderFont font, {
    String? replacement,
    bool fromLibrary = false,
  }) async {
    final previous = fonts.selected;
    if (fonts.busy || (!fromLibrary && !identical(previous, font))) {
      return false;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        final strings = dialog.l10n;
        return AlertDialog(
          scrollable: true,
          title: Text(
            replacement == null
                ? strings.deleteFont
                : strings.readerFontReplace(replacement),
          ),
          content: Text(
            font.name,
            textDirection: dialog.labelDirection(font.name),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(strings.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(strings.delete),
            ),
          ],
        );
      },
    );
    if (confirm != true ||
        !context.mounted ||
        fonts.busy ||
        !identical(fonts.selected, previous)) {
      return false;
    }
    try {
      await fonts.forget(font);
      if (context.mounted) {
        notify(context, context.l10n.fontDeletedSuccessfully);
      }
      return true;
    } on ReaderFontFailure {
      if (context.mounted) {
        notify(context, context.l10n.readerFontDeleteFailed);
      }
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final face = fonts.selected;
    final broken = face != null && fonts.active == null && !fonts.busy;
    return ListTile(
      key: const Key('reader-font-import'),
      contentPadding: EdgeInsets.zero,
      title: Text(strings.importFont),
      subtitle: Text(
        broken
            ? strings.failedToLoadFont(face.name)
            : face == null || face.saved
            ? _limits(context)
            : face.name,
      ),
      enabled: !fonts.busy,
      onTap: fonts.busy ? null : () => _pick(context),
      trailing: fonts.busy
          ? const SizedBox.square(dimension: 24, child: LoadingSpinner())
          : face == null || face.saved
          ? Tooltip(
              message: strings.selectFontFile,
              child: const Icon(Icons.file_open_outlined),
            )
          : IconButton(
              tooltip: strings.deleteFont,
              onPressed: () => confirmRemoval(context, fonts, face),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
    );
  }
}
