import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../preferences/presentation/reader_controls.dart';
import '../../reader/presentation/reader_appearance_controls.dart';
import '../domain/listening_style.dart';

class ListeningAppearance extends StatelessWidget {
  const ListeningAppearance({
    super.key,
    required this.paper,
    required this.reader,
    required this.style,
    required this.save,
  });

  final ReadingPreferences paper, reader;
  final ListeningStyle style;
  final Future<void> Function(ListeningStyle) save;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    const defaults = ListeningStyle();
    Widget color(
      String title,
      int value,
      int fallback,
      ListeningStyle Function(int) change, {
      bool transparent = false,
    }) => ReaderColorChoice(
      label: title,
      value: value == fallback ? null : Color(value),
      fallback: Color(fallback),
      transparent: transparent,
      onChanged: (c) => save(change(c?.toARGB32() ?? fallback)),
    );

    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          labels.colorTheme,
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.primary,
            fontWeight: FontWeight.w700,
          ),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(labels.useCustomColors),
          subtitle: Text(
            style.custom ? labels.voiceCustomColors : labels.voiceAppTheme,
          ),
          value: style.custom,
          onChanged: (v) => save(style.copyWith(custom: v)),
        ),
        if (style.custom) ...[
          color(
            labels.background,
            style.background,
            defaults.background,
            (v) => style.copyWith(background: v),
          ),
          color(
            labels.currentParagraphColor,
            style.current,
            defaults.current,
            (v) => style.copyWith(current: v),
          ),
          color(
            labels.currentParagraphHighlight,
            style.mark,
            defaults.mark,
            (v) => style.copyWith(mark: v),
            transparent: true,
          ),
          Text(
            labels.setToTransparentToDisableHighlighting,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          color(
            labels.otherTextColor,
            style.other,
            defaults.other,
            (v) => style.copyWith(other: v),
          ),
          Text(
            labels.colorForNonCurrentParagraphs,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: Space.lg),
        ReaderTypeControls(
          serif: paper.serif,
          fonts: reader.fonts,
          size: paper.size,
          leading: paper.leading,
          prose: paper.prose,
          options: reader.readerOptions,
          saveOptions: reader.saveReaderOptions,
          onChanged: ({size, leading, serif}) async {
            if (size != null) await save(style.copyWith(size: size.round()));
            if (leading != null || serif != null) {
              await reader.update(leading: leading, serif: serif);
            }
          },
        ),
        const SizedBox(height: Space.lg),
        ReaderAlignmentControl(
          options: paper.readerOptions,
          onChanged: (options) =>
              save(style.copyWith(alignment: options.alignment)),
        ),
      ],
    );
  }
}
