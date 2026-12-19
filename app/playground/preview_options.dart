import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'catalog.dart';

class PreviewOptions extends StatelessWidget {
  const PreviewOptions(this.sample, {super.key});
  final ValueNotifier<Preview> sample;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: sample,
    builder: (context, current, _) {
      final s = context.l10n;
      final size = current.size;
      return SingleChildScrollView(
        padding: Space.sheet,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.playgroundOptions,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                const CloseButton(),
              ],
            ),
            _select(
              s.theme,
              current.appearance,
              Appearance.values,
              (value) => value.label(s),
              (value) => sample.value = current.copyWith(appearance: value),
            ),
            _select(
              s.playgroundLocale,
              current.locale,
              AppStrings.supportedLocales.map((value) => value.toLanguageTag()),
              s.languageName,
              (value) => sample.value = current.copyWith(locale: value),
            ),
            _select(
              s.playgroundDirection,
              current.direction?.name ?? 'auto',
              const ['auto', 'rtl', 'ltr'],
              (value) => switch (value) {
                'ltr' => s.playgroundLtr,
                'rtl' => s.playgroundRtl,
                _ => s.playgroundAuto,
              },
              (value) => sample.value = current.copyWith(
                automaticDirection: value == 'auto',
                direction: value == 'rtl'
                    ? TextDirection.rtl
                    : TextDirection.ltr,
              ),
            ),
            if (current.story == Story.states ||
                current.story == Story.downloads)
              _select(
                s.playgroundStates,
                current.scene,
                Scene.values,
                (value) => value.label(s),
                (value) => sample.value = current.copyWith(scene: value),
              ),
            SwitchListTile(
              key: const Key('preview-long-text'),
              contentPadding: EdgeInsets.zero,
              title: Text(s.playgroundLongText),
              value: current.longText,
              onChanged: (value) =>
                  sample.value = current.copyWith(longText: value),
            ),
            Text(s.playgroundViewport),
            Wrap(
              spacing: Space.sm,
              children: [
                for (final (label, preset) in [
                  (s.playgroundPhone, const Size(390, 780)),
                  (s.playgroundTablet, const Size(800, 1024)),
                  (s.playgroundDesktop, const Size(1280, 760)),
                ])
                  OutlinedButton(
                    onPressed: () =>
                        sample.value = current.copyWith(size: preset),
                    child: Text(label),
                  ),
                IconButton(
                  tooltip: s.playgroundRotate,
                  icon: const Icon(Icons.screen_rotation_outlined),
                  onPressed: () =>
                      sample.value = current.copyWith(size: size.flipped),
                ),
              ],
            ),
            _slider(
              s.playgroundWidth,
              size.width,
              320,
              1440,
              112,
              (value) => sample.value = current.copyWith(
                size: Size(value, size.height),
              ),
            ),
            _slider(
              s.playgroundHeight,
              size.height,
              320,
              1440,
              112,
              (value) => sample.value = current.copyWith(
                size: Size(size.width, value),
              ),
            ),
            _slider(
              s.playgroundScale,
              current.scale,
              1,
              2,
              20,
              (value) => sample.value = current.copyWith(scale: value),
            ),
            Text(
              s.playgroundLink,
              style: Theme.of(context).textTheme.labelLarge,
            ),
            SelectableText(
              current.uri.toString(),
              textDirection: TextDirection.ltr,
            ),
          ],
        ),
      );
    },
  );

  Widget _select<T extends Object>(
    String label,
    T value,
    Iterable<T> choices,
    String Function(T) describe,
    ValueChanged<T> apply,
  ) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Space.xs),
    child: InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          value: value,
          isExpanded: true,
          isDense: true,
          items: [
            for (final choice in choices)
              DropdownMenuItem(
                value: choice,
                child: Text(describe(choice), overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (next) {
            if (next != null) apply(next);
          },
        ),
      ),
    ),
  );

  Widget _slider(
    String label,
    double value,
    double min,
    double max,
    int divisions,
    ValueChanged<double> apply,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: Space.sm),
      Row(
        children: [
          Expanded(child: Text(label)),
          Text(value.toStringAsFixed(max == 2 ? 2 : 0)),
        ],
      ),
      Semantics(
        label: label,
        child: Slider(
          min: min,
          max: max,
          divisions: divisions,
          value: value,
          onChanged: apply,
        ),
      ),
    ],
  );
}
