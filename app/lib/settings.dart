import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design/theme.dart';
import 'features/preferences/presentation/reader_controls.dart';
import 'features/reader/domain/reader_options.dart';
import 'features/reader/fonts.dart';

enum ShelfLayout { compact, comfortable, cover, list }

class ReadingPreferences extends ChangeNotifier {
  ReadingPreferences(this._store, {ReaderFontRepository? fontRepository}) {
    final repository =
        fontRepository ?? (_store == null ? null : readerFontRepository);
    fonts = repository == null
        ? null
        : ReaderFonts(
            files: repository,
            record: _store?.get(_fontKey),
            persist: _saveFont,
            changed: () {
              if (hasListeners) notifyListeners();
            },
          );
    unawaited(fonts?.restore());
  }

  /// A player can change layout without taking ownership of file selection.
  ReadingPreferences.preview(ReadingPreferences parent)
    : _store = null,
      fonts = parent.fonts;

  static const _fontKey = 'readerFont.v1';
  late final ReaderFonts? fonts;

  Future<void> _saveFont(String? value) async {
    final store = _store;
    if (store == null) return;
    final saved = value == null
        ? await store.remove(_fontKey)
        : await store.setString(_fontKey, value);
    if (!saved) throw StateError('Could not save the selected font.');
  }

  final SharedPreferences? _store;

  final _sessionViews = <int, String>{};

  String? chapterView(int bookId) {
    final stored = _store?.get('chapterView.v1.$bookId');
    return stored is String ? stored : _sessionViews[bookId];
  }

  Future<void> saveChapterView(int bookId, String value) async {
    final store = _store;
    if (store == null) {
      _sessionViews[bookId] = value;
    } else if (!await store.setString('chapterView.v1.$bookId', value)) {
      throw StateError('Could not save the chapter view.');
    }
  }

  late ShelfLayout browseLayout = ShelfLayout.values.firstWhere(
    (v) => v.name == _store?.get('browseLayout.v1'),
    orElse: () => ShelfLayout.compact,
  );

  Future<void> saveBrowseLayout(ShelfLayout value) async {
    final store = _store;
    if (store != null &&
        !await store.setString('browseLayout.v1', value.name)) {
      throw StateError('Could not save the browsing layout.');
    }
    browseLayout = value;
    notifyListeners();
  }

  Palette get palette => Palette.values.firstWhere(
    (p) => p.name == _store?.getString('palette'),
    orElse: () => _palette,
  );
  Palette _palette = Palette.system;
  late double size = _store?.getDouble('size') ?? 20;
  late double leading = _store?.getDouble('leading') ?? 1.55;
  static const _readerKey = 'readerOptions.v1';
  late ReaderOptions _readerOptions = ReaderOptions.restore(
    _store?.get(_readerKey),
  );
  ReaderOptions get readerOptions => _readerOptions;
  double get sideMargin =>
      readerOptions.margin?.toDouble() ?? size.clamp(12, 32);
  double get verticalMargin =>
      readerOptions.verticalMargin?.toDouble() ??
      (size * .8).roundToDouble().clamp(8, 24);

  Future<void> saveReaderOptions(ReaderOptions options) async {
    final previous = readerOptions;
    _readerOptions = options;
    notifyListeners();
    try {
      final store = _store;
      if (store != null &&
          !await store.setString(_readerKey, options.encode())) {
        throw StateError('Could not save reading controls.');
      }
    } catch (_) {
      if (identical(_readerOptions, options)) {
        _readerOptions = previous;
        notifyListeners();
      }
      rethrow;
    }
  }

  double get paragraphSpace => readerOptions.spacing(size);
  late String languageTag = _store?.getString('languageTag') ?? '';
  late String shelfView = _store?.getString('shelfView.v1') ?? '';
  late bool trackReading = _store?.getBool('trackReading') ?? true;
  late bool showPageNumber = _store?.getBool('showPageNumber') ?? true;
  late bool showCurrentTime = _store?.getBool('showCurrentTime') ?? false;
  late bool keepScreenOn = _store?.getBool('keepScreenOn') ?? false;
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
    String? shelfView,
    double? size,
    double? leading,
    bool? serif,
    bool? trackReading,
    bool? showPageNumber,
    bool? showCurrentTime,
    bool? keepScreenOn,
    bool? incognito,
    bool? grid,
    ShelfLayout? layout,
    int? columns,
  }) async {
    final store = _store;
    final writes = <Future<bool>>[];
    if (shelfView != null) {
      this.shelfView = shelfView;
      if (store != null) writes.add(store.setString('shelfView.v1', shelfView));
    }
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
    if (trackReading != null) {
      this.trackReading = trackReading;
      if (store != null) {
        writes.add(store.setBool('trackReading', trackReading));
      }
    }
    if (showPageNumber != null) {
      this.showPageNumber = showPageNumber;
      if (store != null) {
        writes.add(store.setBool('showPageNumber', showPageNumber));
      }
    }
    if (showCurrentTime != null) {
      this.showCurrentTime = showCurrentTime;
      if (store != null) {
        writes.add(store.setBool('showCurrentTime', showCurrentTime));
      }
    }
    if (keepScreenOn != null) {
      this.keepScreenOn = keepScreenOn;
      if (store != null) {
        writes.add(store.setBool('keepScreenOn', keepScreenOn));
      }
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
  const PreferencesSheet({super.key, required this.settings, this.navigation});
  final ReadingPreferences settings;
  final WidgetBuilder? navigation;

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
          AppearanceChoices(
            value: settings.palette,
            onChanged: (v) => settings.update(palette: v),
          ),
          const SizedBox(height: Space.lg),
          settings.typeControls,
          if (navigation != null) ...[
            const SizedBox(height: Space.lg),
            navigation!(context),
          ],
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
  ReaderTypeControls get typeControls => ReaderTypeControls(
    serif: serif,
    size: size,
    leading: leading,
    prose: prose,
    onChanged: update,
    options: readerOptions,
    fonts: fonts,
    saveOptions: saveReaderOptions,
  );

  TextStyle get prose => TextStyle(
    fontFamily: fonts?.active?.family ?? (serif ? 'Lora' : null),
    fontSize: size,
    height: (size * leading).round() / size,
    fontWeight: FontWeight(readerOptions.weight),
    letterSpacing: 0,
  );
}
