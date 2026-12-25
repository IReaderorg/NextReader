import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/reader_font.dart';
import '../domain/reader_fonts.dart';
import 'reader_font_choice.dart';

enum _Section { builtIn, google, saved }

class FontBrowser extends StatefulWidget {
  const FontBrowser({
    super.key,
    required this.fonts,
    required this.catalog,
    required this.builtins,
    this.initialFamily,
  });
  final ReaderFonts fonts;
  final FontCatalog catalog;
  final Widget builtins;
  final String? initialFamily;

  @override
  State<FontBrowser> createState() => _FontBrowserState();
}

String _style(AppStrings s, String variant) {
  final italic = variant.endsWith('i');
  final number = int.tryParse(
    italic ? variant.substring(0, variant.length - 1) : variant,
  );
  if (number == null) return s.customFonts;
  return [s.formatNumber(number), if (italic) s.fontItalic].join(' · ');
}

class _FontBrowserState extends State<FontBrowser> {
  final _search = TextEditingController();
  final _list = ScrollController(keepScrollOffset: false);
  final _families = <FontFamilyEntry>[];
  final _previews = <(String, String, String), Uint8List>{};
  List<String> _scripts = const [];
  List<SavedFace> _saved = const [];
  _Section _section = _Section.builtIn;
  String _order = 'popular', _script = '', _category = '';
  int _revision = 0, _total = 0;
  bool _loading = false, _failed = false, _favorites = false, _busy = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final family = widget.initialFamily;
    if (family == null || family.isEmpty) return;
    _search.text = family;
    _section = _Section.google;
    // The local catalog includes saved variants. Opening the preset family
    // starts no preview request or download.
    unawaited(_load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final bytes in _previews.values) {
      unawaited(MemoryImage(bytes).evict());
    }
    _search.dispose();
    _list.dispose();
    super.dispose();
  }

  void _reload({bool typing = false}) {
    _timer?.cancel();
    _revision++;
    if (_list.hasClients) _list.jumpTo(0);
    setState(() {
      _families.clear();
      _total = 0;
      _loading = true;
      _failed = false;
    });
    if (typing) {
      _timer = Timer(const Duration(milliseconds: 240), _load);
    } else {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final revision = ++_revision;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final result = await widget.catalog.browse(
        search: _search.text,
        category: _category,
        script: _script,
        order: _section == _Section.saved ? 'saved' : _order,
        favoritesOnly: _favorites,
        offset: _families.length,
      );
      if (!mounted || revision != _revision) return;
      setState(() {
        if (_families.isEmpty) _scripts = result.scripts;
        _families.addAll(result.families);
        _total = result.total;
        _saved = result.downloads;
      });
    } on ReaderFontFailure {
      if (mounted && revision == _revision) setState(() => _failed = true);
    } finally {
      if (mounted && revision == _revision) setState(() => _loading = false);
    }
  }

  void _switch(_Section next) {
    if (_section == next) return;
    FocusScope.of(context).unfocus();
    _timer?.cancel();
    _revision++;
    setState(() => _section = next);
    if (next != _Section.builtIn) _reload();
  }

  Future<void> _favorite(FontFamilyEntry entry) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.catalog.favorite(entry.name, !entry.favorite);
      if (!mounted) return;
      if (_favorites) {
        _reload();
      } else {
        final index = _families.indexWhere((f) => f.name == entry.name);
        if (index >= 0) {
          setState(
            () => _families[index] = (
              name: entry.name,
              category: entry.category,
              variants: entry.variants,
              favorite: !entry.favorite,
            ),
          );
        }
      }
    } on ReaderFontFailure {
      if (mounted) notify(context, context.l10n.fontCatalogError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply(ReaderFont font) async {
    if (_busy || widget.fonts.busy) return;
    setState(() => _busy = true);
    try {
      await widget.fonts.use(font);
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context);
      }
    } on ReaderFontFailure {
      if (mounted) notify(context, context.l10n.fontApplyError);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showFamily(FontFamilyEntry entry) async {
    FocusScope.of(context).unfocus();
    final selected = await sheet<ReaderFont>(
      context,
      _Specimen(
        family: entry,
        catalog: widget.catalog,
        script: _script,
        saved: _saved.where((face) => face.family == entry.name).toList(),
        previews: _previews,
        onSaved: (face) {
          if (!mounted) return;
          setState(
            () => _saved = [
              for (final item in _saved)
                if (item.font.digest != face.font.digest &&
                    (item.family != face.family ||
                        item.variant != face.variant))
                  item,
              face,
            ],
          );
        },
      ),
    );
    if (selected != null && mounted) await _apply(selected);
  }

  Widget _filter(
    String label,
    String current,
    Map<String, String> values,
    ValueChanged<String> change,
  ) => PopupMenuButton<String>(
    tooltip: label,
    initialValue: current,
    onSelected: (value) {
      change(value);
      _reload();
    },
    itemBuilder: (_) => [
      for (final item in values.entries)
        CheckedPopupMenuItem(
          value: item.key,
          checked: item.key == current,
          child: Text(item.value),
        ),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.sm),
      child: Row(
        children: [
          Text(current.isEmpty ? label : values[current] ?? current),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
    ),
  );

  Map<String, String> _categories(AppStrings s) => {
    'Serif': s.fontSerif,
    'Sans Serif': s.fontSans,
    'Display': s.fontDisplay,
    'Handwriting': s.fontHand,
    'Monospace': s.fontMono,
  };

  String _scriptName(AppStrings s, String id) => switch (id) {
    'arabic' => [s.languageName('ar'), s.languageName('fa')].join(' · '),
    'japanese' => s.languageName('ja'),
    'korean' => s.languageName('ko'),
    'chinese-simplified' => s.languageName('zh-CN'),
    'chinese-traditional' => s.languageName('zh-TW'),
    'bengali' => s.languageName('bn'),
    'malayalam' => s.languageName('ml'),
    'thai' => s.languageName('th'),
    'vietnamese' => s.languageName('vi'),
    'sinhala' => s.languageName('si'),
    '' => s.all,
    _ => id.replaceAll('-', ' '),
  };

  Future<void> _pickScript() async {
    FocusScope.of(context).unfocus();
    final selected = await sheet<String>(
      context,
      ListView.builder(
        itemCount: _scripts.length + 1,
        itemBuilder: (context, index) {
          final code = index == 0 ? '' : _scripts[index - 1];
          return ListTile(
            title: Text(_scriptName(context.l10n, code)),
            selected: _script == code,
            trailing: _script == code ? const Icon(Icons.check_rounded) : null,
            onTap: () => Navigator.pop(context, code),
          );
        },
      ),
    );
    if (mounted && selected != null && selected != _script) {
      _script = selected;
      _reload();
    }
  }

  Widget _header(BuildContext context) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _search,
          maxLength: 100,
          onChanged: (_) => _reload(typing: true),
          onTapOutside: (_) => FocusScope.of(context).unfocus(),
          decoration: InputDecoration(
            counterText: '',
            prefixIcon: const Icon(Icons.search_rounded),
            hintText: s.readerFontHint,
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: s.clearSearch,
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () {
                      _search.clear();
                      _reload();
                    },
                  ),
            isDense: true,
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              FilterChip(
                label: Text(s.fontFavorites),
                selected: _favorites,
                onSelected: (value) {
                  _favorites = value;
                  _reload();
                },
              ),
              _filter(s.sortBy, _order, {
                'popular': s.fontPopular,
                'name': s.fontAlpha,
                'newest': s.fontNewest,
              }, (v) => _order = v),
              _filter(s.fontStyle, _category, {
                '': s.all,
                ..._categories(s),
              }, (v) => _category = v),
              TextButton.icon(
                onPressed: _scripts.isEmpty ? null : _pickScript,
                icon: const Icon(Icons.translate_rounded),
                label: Text(
                  _script.isEmpty ? s.fontScript : _scriptName(s, _script),
                ),
              ),
            ],
          ),
        ),
        Text(s.fontPrivacy, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: Space.sm),
      ],
    );
  }

  Widget _savedRow(SavedFace row) {
    final s = context.l10n;
    final active = widget.fonts.active?.digest == row.font.digest;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      selected: active,
      leading: Icon(
        active ? Icons.check_circle_rounded : Icons.font_download_outlined,
      ),
      title: Text(
        row.family,
        textDirection: context.labelDirection(row.family),
      ),
      subtitle: Text(_style(s, row.variant)),
      onTap: _busy ? null : () => _apply(row.font),
      trailing: IconButton(
        tooltip: s.deleteFont,
        icon: const Icon(Icons.delete_outline_rounded),
        onPressed: _busy
            ? null
            : () async {
                final removed = await ReaderFontChoice.confirmRemoval(
                  context,
                  widget.fonts,
                  row.font,
                  fromLibrary: true,
                );
                if (mounted && removed) _reload();
              },
      ),
    );
  }

  Widget _familyRow(FontFamilyEntry row) {
    final s = context.l10n;
    final offline = _saved.any(
      (f) => f.family == row.name && f.variant.isNotEmpty,
    );
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(row.name, textDirection: context.labelDirection(row.name)),
      subtitle: Text(_categories(s)[row.category] ?? row.category),
      leading: IconButton(
        tooltip: row.favorite ? s.bookUnfavorite : s.bookFavorite,
        onPressed: _busy ? null : () => _favorite(row),
        icon: Icon(
          row.favorite ? Icons.star_rounded : Icons.star_border_rounded,
        ),
      ),
      trailing: offline
          ? Icon(Icons.offline_pin_outlined, semanticLabel: s.downloaded)
          : const Icon(Icons.chevron_right_rounded),
      onTap: () => _showFamily(row),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final mine = _section == _Section.saved;
    final count = mine ? _saved.length : _families.length;
    return Column(
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: Space.gutter,
          child: Row(
            spacing: Space.sm,
            children: [
              for (final item in {
                _Section.builtIn: s.fontBuiltIn,
                _Section.google: s.fontGoogle,
                _Section.saved: s.fontMine,
              }.entries)
                ChoiceChip(
                  label: Text(item.value),
                  selected: item.key == _section,
                  onSelected: (_) => _switch(item.key),
                ),
            ],
          ),
        ),
        const SizedBox(height: Space.sm),
        Expanded(
          child: _section == _Section.builtIn
              ? widget.builtins
              : ListView.builder(
                  key: ValueKey(_section),
                  controller: _list,
                  padding: const EdgeInsets.fromLTRB(
                    Space.page,
                    0,
                    Space.page,
                    Space.xl,
                  ),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: count + 2,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return mine
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ReaderFontChoice(
                                  fonts: widget.fonts,
                                  onImported: () => _reload(),
                                ),
                                Text(
                                  s.fontLimits,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                const Divider(),
                              ],
                            )
                          : _header(context);
                    }
                    if (index <= count) {
                      return mine
                          ? _savedRow(_saved[index - 1])
                          : _familyRow(_families[index - 1]);
                    }
                    if (_loading || _busy) {
                      return const LoadingBar();
                    }
                    if (_failed) {
                      return Column(
                        children: [
                          Text(s.fontCatalogError),
                          TextButton(onPressed: _load, child: Text(s.retry)),
                        ],
                      );
                    }
                    if (count == 0) {
                      return Padding(
                        padding: const EdgeInsets.all(Space.lg),
                        child: Text(
                          mine ? s.fontEmpty : s.noMatchesFound,
                          textAlign: TextAlign.center,
                        ),
                      );
                    }
                    if (!mine && count < _total) {
                      return TextButton(onPressed: _load, child: Text(s.more));
                    }
                    return FilledButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(s.done),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _Specimen extends StatefulWidget {
  const _Specimen({
    required this.family,
    required this.catalog,
    required this.script,
    required this.saved,
    required this.onSaved,
    required this.previews,
  });
  final FontFamilyEntry family;
  final FontCatalog catalog;
  final String script;
  final List<SavedFace> saved;
  final ValueChanged<SavedFace> onSaved;
  final Map<(String, String, String), Uint8List> previews;

  @override
  State<_Specimen> createState() => _SpecimenState();
}

class _SpecimenState extends State<_Specimen> {
  late String _variant;
  late Future<Uint8List> _image;
  bool _downloading = false, _failed = false;
  late final _styles = [...widget.saved];
  ReaderFont? get _saved =>
      _styles.where((f) => f.variant == _variant).firstOrNull?.font;

  @override
  void initState() {
    super.initState();
    _variant =
        widget.saved
            .where((d) => widget.family.variants.contains(d.variant))
            .firstOrNull
            ?.variant ??
        widget.family.variants.first;
    _image = _preview();
  }

  Future<Uint8List> _preview() async {
    final key = (widget.family.name, _variant, widget.script);
    final cache = widget.previews;
    final cached = cache[key];
    if (cached != null) return cached;
    // Let rapid weight changes settle before starting a network request.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (!mounted || key.$2 != _variant) throw const ReaderFontFailure();
    final bytes = await widget.catalog.preview(key.$1, key.$2, key.$3);
    if (mounted) {
      if (cache.length >= 12) {
        final oldest = cache.remove(cache.keys.first);
        if (oldest != null) unawaited(MemoryImage(oldest).evict());
      }
      cache[key] = bytes;
    }
    return bytes;
  }

  Future<void> _download() async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _failed = false;
    });
    final family = widget.family.name;
    final onSaved = widget.onSaved;
    try {
      final font = await widget.catalog.download(family, _variant);
      final item = (family: family, variant: _variant, font: font);
      onSaved(item);
      if (!mounted) return;
      setState(() {
        _styles.add(item);
        _image = _preview();
      });
    } on ReaderFontFailure {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final face = _saved;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.family.name,
            style: theme.textTheme.titleLarge,
            textDirection: context.labelDirection(widget.family.name),
          ),
          const SizedBox(height: Space.md),
          DropdownButton<String>(
            value: _variant,
            isExpanded: true,
            items: [
              for (final v in widget.family.variants)
                DropdownMenuItem(value: v, child: Text(_style(s, v))),
            ],
            onChanged: _downloading
                ? null
                : (v) {
                    if (v == null || v == _variant) return;
                    setState(() {
                      _variant = v;
                      _failed = false;
                      _image = _preview();
                    });
                  },
          ),
          const SizedBox(height: Space.sm),
          Card.filled(
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: FutureBuilder<Uint8List>(
                key: ValueKey(_variant),
                future: _image,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Column(
                      children: [
                        Text(s.fontPreviewError),
                        TextButton(
                          onPressed: () => setState(() => _image = _preview()),
                          child: Text(s.retry),
                        ),
                      ],
                    );
                  }
                  return SizedBox(
                    height: 92,
                    child: snapshot.hasData
                        ? Image.memory(
                            snapshot.requireData,
                            fit: BoxFit.contain,
                            color: theme.colorScheme.onSurface,
                            colorBlendMode: BlendMode.srcIn,
                            semanticLabel: s.fontPreview,
                          )
                        : const Center(child: LoadingSpinner()),
                  );
                },
              ),
            ),
          ),
          if (_downloading) const LoadingBar(),
          if (_failed)
            Text(
              s.fontDownloadError,
              style: TextStyle(color: theme.colorScheme.error),
            ),
          if (face == null)
            Text(s.fontLimits, style: theme.textTheme.bodySmall),
          const SizedBox(height: Space.md),
          FilledButton.icon(
            icon: Icon(
              face == null ? Icons.download_rounded : Icons.check_rounded,
            ),
            label: Text(face == null ? s.download : s.apply),
            onPressed: _downloading
                ? null
                : face == null
                ? _download
                : () => Navigator.pop(context, face),
          ),
        ],
      ),
    );
  }
}
