import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../domain/translation_settings.dart';

String translationLimitsLabel(
  AppStrings s,
  TranslationProviderKind provider, {
  TranslationTuning? tuning,
  SavedTranslationModel? saved,
}) {
  String limit(int? value) =>
      value == null || value == 0 ? s.auto : s.formatNumber(value);
  return [
    if (provider.usesModel)
      s.communityPair(
        s.tuningContext,
        limit(tuning?.contextTokens ?? saved?.contextTokens),
      ),
    s.communityPair(
      s.tuningParagraphs,
      limit(tuning?.paragraphs ?? saved?.paragraphs),
    ),
  ].join('\n');
}

/// The draft stays inside the provider editor until the user saves it.
class TranslationTuningControls extends StatefulWidget {
  const TranslationTuningControls({
    super.key,
    required this.initial,
    required this.usesModel,
    required this.onChanged,
  });

  final TranslationTuning initial;
  final bool usesModel;
  final ValueChanged<TranslationTuning> onChanged;

  @override
  State<TranslationTuningControls> createState() => _TuningState();
}

class _TuningState extends State<TranslationTuningControls> {
  late int tokens = widget.initial.contextTokens;
  late int paragraphs = widget.initial.paragraphs;
  late int delay = widget.initial.delayMs;
  late TranslationStyle style = widget.initial.style;
  late TranslationTone tone = widget.initial.tone;
  late bool preserve = widget.initial.preserveNovelStyle;
  late bool hideWarning = widget.initial.hideBatchWarning;

  void change(VoidCallback edit) {
    setState(edit);
    widget.onChanged(
      TranslationTuning(
        contextTokens: tokens,
        paragraphs: paragraphs,
        delayMs: delay,
        style: style,
        tone: tone,
        preserveNovelStyle: preserve,
        hideBatchWarning: hideWarning,
      ),
    );
  }

  Widget choices<T>(
    String title,
    Map<T, String> labels,
    T current,
    ValueChanged<T> select, {
    Widget? trailing,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(title, style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: Space.xs),
      Wrap(
        spacing: Space.sm,
        children: [
          for (final option in labels.entries)
            ChoiceChip(
              selected: current == option.key,
              label: Text(option.value),
              onSelected: (_) => select(option.key),
            ),
          ?trailing,
        ],
      ),
    ],
  );

  Widget count(
    String title,
    int current,
    List<int> options,
    int min,
    int max,
    ValueChanged<int> select,
  ) {
    final s = context.l10n;
    final custom = current != 0 && !options.contains(current);
    return choices<int>(
      title,
      {
        0: s.auto,
        for (final n in options)
          n: n >= 8192
              ? s.suiteTokens(s.formatNumber(n ~/ 1024))
              : s.formatNumber(n),
      },
      current,
      select,
      trailing: ChoiceChip(
        selected: custom,
        label: Text(custom ? s.formatNumber(current) : s.tuningCustom),
        onSelected: (_) async {
          final result = await showDialog<int>(
            context: context,
            builder: (_) => _CustomLimit(
              title: title,
              min: min,
              max: max,
              current: current,
            ),
          );
          if (mounted &&
              result != null &&
              ModalRoute.of(context)?.isCurrent == true) {
            select(result);
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final duration = s.tuningMs(s.formatNumber(delay));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.usesModel) ...[
          choices<TranslationStyle>(
            s.tuningStyle,
            {
              TranslationStyle.general: s.general,
              TranslationStyle.literary: s.tuningLiterary,
              TranslationStyle.creative: s.tuningCreative,
              TranslationStyle.dialogue: s.tuningDialogue,
            },
            style,
            (value) => change(() => style = value),
          ),
          const SizedBox(height: Space.md),
          choices<TranslationTone>(
            s.tuningTone,
            {
              TranslationTone.neutral: s.tuningNeutral,
              TranslationTone.formal: s.tuningFormal,
              TranslationTone.casual: s.tuningCasual,
              TranslationTone.humorous: s.tuningHumorous,
            },
            tone,
            (value) => change(() => tone = value),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: Text(s.tuningNovel),
            value: preserve,
            onChanged: (value) => change(() => preserve = value),
          ),
          count(
            s.tuningContext,
            tokens,
            const [8192, 16384, 32768, 65536],
            2048,
            131072,
            (value) => change(() => tokens = value),
          ),
          Text(
            s.tuningContextHint,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: Space.md),
        ],
        count(
          s.tuningParagraphs,
          paragraphs,
          const [5, 10, 15, 20],
          1,
          32,
          (value) => change(() => paragraphs = value),
        ),
        const SizedBox(height: Space.md),
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(s.tuningDelay),
          subtitle: Text(duration),
        ),
        Slider.adaptive(
          max: 60000,
          divisions: 120,
          label: duration,
          value: delay.toDouble(),
          semanticFormatterCallback: (v) =>
              s.tuningMs(s.formatNumber(v.round())),
          onChanged: (v) => change(() => delay = v.round()),
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(s.tuningHideWarning),
          subtitle: Text(s.tuningWarning),
          value: hideWarning,
          onChanged: (v) => change(() => hideWarning = v),
        ),
      ],
    );
  }
}

class _CustomLimit extends StatefulWidget {
  const _CustomLimit({
    required this.title,
    required this.min,
    required this.max,
    required this.current,
  });
  final String title;
  final int min, max, current;

  @override
  State<_CustomLimit> createState() => _CustomLimitState();
}

class _CustomLimitState extends State<_CustomLimit> {
  late String input = widget.current == 0 ? '' : widget.current.toString();
  bool invalid = false;

  void submit() {
    final n = positiveInteger(input);
    if (n == null || n < widget.min || n > widget.max) {
      setState(() => invalid = true);
      return;
    }
    Navigator.pop(context, n);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final hint = s.tuningRange(
      s.formatNumber(widget.min),
      s.formatNumber(widget.max),
    );
    return AlertDialog(
      scrollable: true,
      title: Text(widget.title),
      content: TextFormField(
        initialValue: input,
        autofocus: true,
        keyboardType: TextInputType.number,
        textDirection: TextDirection.ltr,
        maxLength: 6,
        decoration: InputDecoration(
          helperText: hint,
          helperMaxLines: 3,
          errorText: invalid ? hint : null,
          errorMaxLines: 3,
        ),
        onChanged: (text) => input = text,
        onFieldSubmitted: (_) => submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.cancel),
        ),
        FilledButton(onPressed: submit, child: Text(s.apply)),
      ],
    );
  }
}
