import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../preferences/presentation/reader_controls.dart';
import '../../reader/presentation/reader_appearance_controls.dart';
import '../domain/listening_style.dart';
import '../domain/listening_preferences.dart';

class ListeningAppearance extends StatelessWidget {
  const ListeningAppearance({
    super.key,
    required this.paper,
    required this.reader,
    required this.options,
    required this.save,
  });

  final ReadingPreferences paper, reader;
  final ListeningOptions options;
  final Future<void> Function(ListeningStyle) save;

  @override
  Widget build(BuildContext context) {
    final style = options.style;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListeningPalette(options: options, save: save),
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

TextStyle listeningMark(ListeningStyle style, ColorScheme colors) => TextStyle(
  color: style.custom ? Color(style.current) : colors.onPrimaryContainer,
  backgroundColor: style.custom ? Color(style.mark) : colors.primaryContainer,
);

class ListeningPalette extends StatelessWidget {
  const ListeningPalette({
    super.key,
    required this.options,
    required this.save,
  });

  final ListeningOptions options;
  final Future<void> Function(ListeningStyle) save;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    final style = options.style;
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
        const SizedBox(height: Space.md),
        Text(labels.listeningPreview, style: theme.textTheme.titleSmall),
        const SizedBox(height: Space.sm),
        Material(
          color: style.custom
              ? Color(style.background)
              : theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(Space.md),
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: labels.readerPageExample),
                  const TextSpan(text: '\n\n'),
                  TextSpan(
                    text: labels.listeningExample,
                    style: options.highlight
                        ? listeningMark(style, theme.colorScheme)
                        : null,
                  ),
                ],
              ),
              style: theme.textTheme.bodyLarge?.copyWith(
                fontSize: style.size.toDouble(),
                color: style.custom
                    ? Color(style.other)
                    : theme.colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class HighlightControls extends StatelessWidget {
  const HighlightControls({
    super.key,
    required this.prefs,
    required this.awaiting,
    required this.run,
  });

  final ListeningPreferences prefs;
  final bool awaiting;
  final Future<void> Function(Future<void> Function()) run;

  @override
  Widget build(BuildContext context) {
    final labels = context.l10n;
    return Column(
      children: [
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(labels.speechFollow),
          subtitle: Text(labels.speechFollowHint),
          value: prefs.value.followSpeech,
          onChanged: awaiting
              ? null
              : (v) => run(() => prefs.update(followSpeech: v)),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(labels.currentParagraphHighlight),
          value: prefs.value.highlight,
          onChanged: awaiting
              ? null
              : (v) => run(() => prefs.update(highlight: v)),
        ),
        if (prefs.value.highlight)
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(labels.sentenceHighlighting),
            subtitle: Text(
              prefs.value.sentences
                  ? labels.speechSentences
                  : labels.speechParagraphs,
            ),
            value: prefs.value.sentences,
            onChanged: awaiting
                ? null
                : (v) => run(() => prefs.update(sentences: v)),
          ),
      ],
    );
  }
}
