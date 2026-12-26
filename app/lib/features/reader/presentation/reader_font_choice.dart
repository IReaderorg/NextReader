import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/reader_font.dart';
import '../domain/reader_fonts.dart';

class ReaderFontChoice extends StatelessWidget {
  const ReaderFontChoice({
    super.key,
    required this.fonts,
    this.onImported,
    this.enabled = true,
  });
  final VoidCallback? onImported;
  final ReaderFonts fonts;
  final bool enabled;

  String _limits(BuildContext context) =>
      context.l10n.readerFontFormats(ReaderFont.maxBytes >> 20);

  static bool Function() _owner(BuildContext context, ReaderFonts fonts) {
    final controller = context
        .getInheritedWidgetOfExactType<SecurityScope>()
        ?.notifier;
    final session =
        controller?.ready == true && controller?.profile.protected == true
        ? controller?.coverSession
        : null;
    final route = ModalRoute.of(context);
    return () {
      if (!context.mounted || route?.isCurrent == false) return false;
      final target = context.widget;
      final current = context
          .getInheritedWidgetOfExactType<SecurityScope>()
          ?.notifier;
      return (target is! ReaderFontChoice || identical(target.fonts, fonts)) &&
          identical(current, controller) &&
          current?.sealed != true &&
          (session == null || current?.coverSession == session);
    };
  }

  Future<void> _pick(BuildContext context) async {
    final current = _owner(context, fonts);
    if (!enabled || fonts.busy || !current()) return;
    try {
      if (await fonts.choose() && context.mounted && current()) {
        onImported?.call();
        notify(context, context.l10n.fontImportedSuccessfully);
      }
    } on ReaderFontFailure {
      if (context.mounted && current()) {
        notify(context, context.l10n.failedToLoadFont(_limits(context)));
      }
    }
  }

  Future<void> _retry(BuildContext context, ReaderFont face) async {
    final owner = _owner(context, fonts);
    bool current() => owner() && identical(fonts.selected, face);
    if (!enabled || fonts.busy || !current()) return;
    await fonts.restore(current: current);
    if (context.mounted && current() && fonts.active == null) {
      notify(context, context.l10n.fontApplyError);
    }
  }

  /// Older single-file selections require confirmation before replacement.
  static Future<bool> confirmRemoval(
    BuildContext context,
    ReaderFonts fonts,
    ReaderFont font, {
    String? replacement,
    bool fromLibrary = false,
    bool Function()? current,
  }) async {
    final owner = _owner(context, fonts);
    bool available() => owner() && current?.call() != false;
    final previous = fonts.selected;
    if (!available() ||
        fonts.busy ||
        (!fromLibrary && !identical(previous, font))) {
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
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(font.name, textDirection: dialog.labelDirection(font.name)),
              Text(strings.pluginSize(strings.formatNumber(font.size))),
              if (fonts.active?.digest == font.digest)
                Text(strings.readingFlowActiveFont),
            ],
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
        !available() ||
        fonts.busy ||
        !identical(fonts.selected, previous)) {
      return false;
    }
    try {
      await fonts.forget(font);
      if (context.mounted && available()) {
        notify(context, context.l10n.fontDeletedSuccessfully);
      }
      return true;
    } on ReaderFontFailure {
      if (context.mounted && available()) {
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
    final canPick = enabled && !fonts.busy;
    return ListTile(
      key: const Key('reader-font-import'),
      contentPadding: EdgeInsets.zero,
      title: Text(strings.importFont),
      subtitle: broken
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(strings.failedToLoadFont(face.name)),
                if (!face.saved)
                  Text(strings.pluginSize(strings.formatNumber(face.size))),
                TextButton.icon(
                  onPressed: canPick ? () => _retry(context, face) : null,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(strings.retry),
                ),
              ],
            )
          : face == null || face.saved
          ? Text(_limits(context))
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  face.name,
                  textDirection: context.labelDirection(face.name),
                ),
                Text(strings.pluginSize(strings.formatNumber(face.size))),
              ],
            ),
      enabled: canPick,
      onTap: canPick ? () => _pick(context) : null,
      trailing: fonts.busy
          ? const SizedBox.square(dimension: 24, child: LoadingSpinner())
          : face == null || face.saved
          ? Tooltip(
              message: strings.selectFontFile,
              child: const Icon(Icons.file_open_outlined),
            )
          : IconButton(
              tooltip: strings.deleteFont,
              onPressed: canPick
                  ? () => confirmRemoval(context, fonts, face)
                  : null,
              icon: const Icon(Icons.delete_outline_rounded),
            ),
    );
  }
}
