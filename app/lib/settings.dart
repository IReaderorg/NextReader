import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/theme.dart';

enum ShelfLayout { compact, comfortable, cover, list }

class ReadingPreferences extends ChangeNotifier {
  ReadingPreferences(this._store);
  final SharedPreferences? _store;

  Palette get palette => Palette.values.firstWhere(
    (p) => p.name == _store?.getString('palette'),
    orElse: () => _palette,
  );
  Palette _palette = Palette.system;
  late double size = _store?.getDouble('size') ?? 20;
  late double leading = _store?.getDouble('leading') ?? 1.55;
  double get sideMargin => size.clamp(12, 32);
  double get verticalMargin => (size * .8).roundToDouble().clamp(8, 24);
  double get paragraphSpace => (size / 2).floorToDouble().clamp(4, 24);
  late String languageTag = _store?.getString('languageTag') ?? '';
  late bool incognito = _store?.getBool('incognito') ?? false;
  late bool serif = _store?.getBool('serif') ?? true;
  late ShelfLayout layout = ShelfLayout.values.firstWhere(
    (v) => v.name == _store?.getString('layout'),
    orElse: () => _store?.getBool('grid') == false
        ? ShelfLayout.list
        : ShelfLayout.compact,
  );
  bool get grid => layout != ShelfLayout.list;
  late int columns = (_store?.getInt('columns') ?? 0).clamp(0, 8);

  Future<void> update({
    Palette? palette,
    String? languageTag,
    double? size,
    double? leading,
    bool? serif,
    bool? incognito,
    bool? grid,
    ShelfLayout? layout,
    int? columns,
  }) async {
    final store = _store;
    final writes = <Future<bool>>[];
    if (languageTag != null) {
      this.languageTag = languageTag;
      if (store != null) {
        writes.add(store.setString('languageTag', languageTag));
      }
    }
    if (palette != null) {
      _palette = palette;
      if (store != null) writes.add(store.setString('palette', palette.name));
    }
    if (size != null) {
      this.size = size;
      if (store != null) writes.add(store.setDouble('size', size));
    }
    if (leading != null) {
      this.leading = leading;
      if (store != null) writes.add(store.setDouble('leading', leading));
    }
    if (incognito != null) {
      this.incognito = incognito;
      if (store != null) writes.add(store.setBool('incognito', incognito));
    }
    if (serif != null) {
      this.serif = serif;
      if (store != null) writes.add(store.setBool('serif', serif));
    }
    if (grid != null) layout = grid ? ShelfLayout.compact : ShelfLayout.list;
    if (layout != null) {
      this.layout = layout;
      if (store != null) writes.add(store.setString('layout', layout.name));
    }
    if (columns != null) {
      this.columns = columns.clamp(0, 8);
      if (store != null) writes.add(store.setInt('columns', this.columns));
    }
    notifyListeners();
    await Future.wait(writes);
  }
}

class PreferencesSheet extends StatelessWidget {
  const PreferencesSheet({super.key, required this.settings});
  final ReadingPreferences settings;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final type = Theme.of(context).textTheme;
      return ListView(
        shrinkWrap: true,
        padding: Space.sheet,
        children: [
          Text('Reading preferences', style: type.titleLarge),
          const SizedBox(height: Space.xl),
          Text(context.l10n.appearance, style: type.titleMedium),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final choice in Palette.values)
                ChoiceChip(
                  label: Text(switch (choice) {
                    Palette.system => context.l10n.system,
                    Palette.paper => 'Paper',
                    Palette.night => context.l10n.dark,
                    Palette.oled => 'OLED',
                    Palette.ink => 'E-Ink',
                  }),
                  selected: settings.palette == choice,
                  onSelected: (_) => settings.update(palette: choice),
                ),
            ],
          ),
          const SizedBox(height: Space.lg),
          Text('Type and spacing', style: type.titleMedium),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Serif typeface'),
            value: settings.serif,
            onChanged: (v) => settings.update(serif: v),
          ),
          Text('Text size  ·  ${settings.size.round()}'),
          Slider(
            min: 14,
            max: 36,
            divisions: 22,
            value: settings.size,
            onChanged: (v) => settings.update(size: v),
          ),
          Text('Line height  ·  ${settings.leading.toStringAsFixed(1)}'),
          Slider(
            min: 1.2,
            max: 2.2,
            divisions: 10,
            value: settings.leading,
            onChanged: (v) => settings.update(leading: v),
          ),
          const Divider(),
          Text(
            'The first light of the morning fell across the open page.',
            style: settings.prose,
          ),
          const SizedBox(height: Space.lg),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      );
    },
  );
}

extension ReaderTypography on ReadingPreferences {
  TextStyle get prose => TextStyle(
    fontFamily: serif ? 'Lora' : null,
    fontSize: size,
    height: (size * leading).round() / size,
    fontWeight: FontWeight.w400,
    letterSpacing: 0,
  );
}
