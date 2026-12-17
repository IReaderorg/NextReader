import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/theme.dart';

class ReadingPreferences extends ChangeNotifier {
  ReadingPreferences(this._store);
  final SharedPreferences? _store;

  Palette get palette => Palette.values.firstWhere(
    (p) => p.name == _store?.getString('palette'),
    orElse: () => _palette,
  );
  Palette _palette = Palette.system;
  late double size = _store?.getDouble('size') ?? 20;
  late double leading = _store?.getDouble('leading') ?? 1.7;
  late bool serif = _store?.getBool('serif') ?? true;
  late bool grid = _store?.getBool('grid') ?? true;

  Future<void> update({
    Palette? palette,
    double? size,
    double? leading,
    bool? serif,
    bool? grid,
  }) async {
    final store = _store;
    final writes = <Future<bool>>[];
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
    if (serif != null) {
      this.serif = serif;
      if (store != null) writes.add(store.setBool('serif', serif));
    }
    if (grid != null) {
      this.grid = grid;
      if (store != null) writes.add(store.setBool('grid', grid));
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
          Text('Appearance', style: type.titleMedium),
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final choice in Palette.values)
                ChoiceChip(
                  label: Text(switch (choice) {
                    Palette.system => 'System',
                    Palette.paper => 'Paper',
                    Palette.night => 'Dark',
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
    height: leading,
  );
}
