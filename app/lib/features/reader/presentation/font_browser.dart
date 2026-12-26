import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show TextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../preferences/presentation/reader_controls.dart'
    show ReaderOptionSlider, serifReaderFamily, sansReaderFamily;
import '../../security/security_controller.dart';
import '../domain/bilingual.dart' show ReaderPreset;
import '../domain/reader_font.dart';
import '../domain/reader_fonts.dart';
import 'reader_font_choice.dart';

part 'font_comparison.dart';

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

class _FontBrowserState extends State<FontBrowser> with WidgetsBindingObserver {
  final _search = TextEditingController();
  final _savedSearch = TextEditingController();
  final _list = ScrollController();
  final _listSlot = Object();
  // Only metadata is paged here. Preview requests start in the specimen sheet.
  final _pages = <int, List<FontFamilyEntry>>{};
  final _wanted = <int>{};
  final _previews = _PreviewWindow();
  final _offline = <String, Map<String, ReaderFont>>{};
  final _compared = <String>{};
  (String, String)? _lastStyle;
  (String, String)? _downloadingStyle;
  List<String> _scripts = const [];
  List<SavedFace> _saved = const [];
  List<SavedFace> _ordered = const [];
  int? _savedBytes;
  bool _savedKnown = false;
  bool _largest = false, _currentOnly = false;
  _Section _section = _Section.builtIn;
  String _catalogQuery = '';
  String _order = 'popular', _script = '', _category = '';
  int _revision = 0, _total = 0, _shown = 0, _pageSize = 1;
  int _owner = 0, _savedRevision = 0;
  int? _fetching, _failedOffset, _visiblePage;
  bool _queued = false;
  bool _incognito = false;
  (SecurityController?, int?, bool)? _session;
  ModalRoute<dynamic>? _childRoute;
  bool _loading = false, _failed = false, _favorites = false, _busy = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _list.addListener(_approachingEnd);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final incognito = ReadingScope.maybeOf(context)?.incognito == true;
    if (_incognito != incognito) {
      _incognito = incognito;
      _previews.clear();
      _compared.clear();
      _closeChild();
    }
    final security = SecurityScope.maybeOf(context);
    // A native font chooser also backgrounds an unprotected reader.
    final session =
        security?.ready == true && security?.profile.protected == true
        ? security?.coverSession
        : null;
    final next = (security, session, security?.sealed == true);
    if (_session == next) return;
    _session = next;
    _resetOwner();
  }

  @override
  void didUpdateWidget(FontBrowser oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.fonts, widget.fonts) ||
        !identical(oldWidget.catalog, widget.catalog) ||
        oldWidget.initialFamily != widget.initialFamily) {
      _resetOwner();
    }
  }

  void _resetOwner() {
    _owner++;
    _resetPages();
    _previews.clear();
    _compared.clear();
    _closeChild();
    _search.clear();
    _savedSearch.clear();
    _lastStyle = _downloadingStyle = null;
    _largest = _currentOnly = false;
    _savedKnown = false;
    _setSaved(const []);
    _scripts = const [];
    _order = 'popular';
    _category = _script = '';
    _favorites = _busy = false;
    _section = _Section.builtIn;
    final family = widget.initialFamily;
    _catalogQuery = family?.trim() ?? '';
    if (_session?.$3 == true) return;
    if (family != null && family.isNotEmpty) {
      _search.text = family;
      _section = _Section.google;
    } else if (widget.fonts.selected != null) {
      _section = _Section.saved;
    } else {
      return;
    }
    _loading = true;
    final owner = _owner;
    scheduleMicrotask(() {
      if (_current(owner)) unawaited(_load(0));
    });
  }

  bool _current(int owner) {
    final session = _session;
    return mounted &&
        _owner == owner &&
        session != null &&
        !session.$3 &&
        session.$1?.sealed != true &&
        (session.$2 == null || session.$2 == session.$1?.coverSession);
  }

  void _closeChild() {
    final route = _childRoute;
    _childRoute = null;
    _dismiss(route);
  }

  void _dismiss(ModalRoute<dynamic>? route) {
    if (route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _previews.clear();
    }
  }

  @override
  void didHaveMemoryPressure() {
    _previews.clear();
    while (_pages.length > 2) {
      _pages.remove(_pages.keys.first);
    }
  }

  @override
  void dispose() {
    _owner++;
    _revision++;
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _closeChild();
    _previews.clear();
    _search.dispose();
    _savedSearch.dispose();
    _list.dispose();
    super.dispose();
  }

  void _setSaved(List<SavedFace> faces) {
    _savedRevision++;
    _saved = faces;
    _offline.clear();
    // The catalog contains faces. Several styles can name the same file.
    final sizes = <String, int>{};
    var consistent = true;
    for (final face in faces) {
      final font = face.font;
      if (sizes.putIfAbsent(font.digest, () => font.size) != font.size) {
        consistent = false;
      }
      if (face.variant.isNotEmpty) {
        (_offline[face.family] ??= {})[face.variant] = face.font;
      }
    }
    _savedBytes = consistent
        ? sizes.values.fold<int>(0, (a, b) => a + b)
        : null;
    if (!sizes.containsKey(widget.fonts.active?.digest)) _currentOnly = false;
    _orderSaved();
  }

  void _orderSaved() {
    if (!_largest || _saved.length < 2) {
      _ordered = _saved;
      return;
    }
    // Sort only on a catalog or order change. Equal sizes keep their
    // original order, and the specimen picker keeps its family style order.
    final entries = _saved.indexed.toList()
      ..sort((a, b) {
        final size = b.$2.font.size.compareTo(a.$2.font.size);
        return size == 0 ? a.$1.compareTo(b.$1) : size;
      });
    _ordered = [for (final entry in entries) entry.$2];
  }

  void _stopBrowsing() {
    _timer?.cancel();
    _revision++;
    _wanted.clear();
    _failedOffset = _visiblePage = null;
    _loading = _failed = false;
  }

  void _resetPages() {
    _stopBrowsing();
    _pages.clear();
    _total = _shown = 0;
  }

  void _reload({bool typing = false}) {
    _resetPages();
    _catalogQuery = _search.text.trim();
    if (_list.hasClients && _list.offset != 0) _list.jumpTo(0);
    setState(() => _loading = true);
    if (typing) {
      _timer = Timer(const Duration(milliseconds: 240), () => _load(0));
    } else {
      unawaited(_load(0));
    }
  }

  void _approachingEnd() {
    if (_list.positions.length != 1 ||
        _section != _Section.google ||
        _loading ||
        _failed ||
        _shown >= _total ||
        _shown == 0) {
      return;
    }
    final position = _list.position;
    if (position.hasContentDimensions &&
        position.pixels > 0 &&
        position.extentAfter < position.viewportDimension * .65) {
      _request(_shown);
    }
  }

  void _request(int offset) {
    if (_failedOffset == offset) return;
    final rows = _pages[offset];
    if (_section == _Section.google &&
        rows != null &&
        (rows.length >= _pageSize || offset + rows.length >= _shown)) {
      return;
    }
    _wanted.add(offset);
    if (_wanted.length > 3) _wanted.remove(_wanted.first);
    if (_queued || _fetching != null) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (!mounted || _fetching != null || _wanted.isEmpty) return;
      unawaited(_load(_wanted.last));
    });
  }

  Future<void> _load(int offset) async {
    if (!_current(_owner) || _section == _Section.builtIn) return;
    // A previous filter may still own the local catalog read. Only queue
    // the latest revision, even if it also starts at offset zero.
    if (_fetching != null) {
      if (_section == _Section.saved || _loading && _shown == 0) {
        _wanted.add(offset);
      }
      return;
    }
    final revision = _revision;
    final savedRevision = _savedRevision;
    _fetching = offset;
    _wanted.remove(offset);
    if (!_loading || _failed) {
      setState(() {
        _loading = true;
        if (_failedOffset == offset) {
          _failedOffset = null;
          _failed = false;
        }
      });
    }
    try {
      final mine = _section == _Section.saved;
      final result = await widget.catalog.browse(
        search: mine ? '' : _catalogQuery,
        category: mine ? '' : _category,
        script: mine ? '' : _script,
        order: mine ? 'saved' : _order,
        favoritesOnly: !mine && _favorites,
        offset: offset,
      );
      if (!_current(_owner) || revision != _revision) return;
      setState(() {
        if (_section == _Section.google) {
          if (offset == 0) _scripts = result.scripts;
          final rows = result.families;
          if (_shown == 0 && rows.isNotEmpty) _pageSize = rows.length;
          if (rows.isEmpty && offset < result.total) {
            _failed = true;
            _failedOffset = offset;
          } else {
            if (rows.isNotEmpty) _pages[offset] = List.of(rows);
            final window = (240 ~/ _pageSize).clamp(6, 240);
            while (_pages.length > window) {
              _pages.remove(_pages.keys.first);
            }
            _total = result.total;
            if (offset == _shown) _shown += rows.length;
            if (_shown > _total) _shown = _total;
          }
        }
        if (_savedRevision == savedRevision) {
          _setSaved(result.downloads);
          _savedKnown = mine || result.downloads.isNotEmpty;
        }
      });
    } on ReaderFontFailure {
      if (mounted && revision == _revision) {
        setState(() {
          _failed = true;
          _failedOffset = offset;
        });
      }
    } finally {
      if (mounted) {
        _fetching = null;
        if (revision == _revision) {
          _wanted.remove(offset);
          setState(() => _loading = false);
        }
        if (_wanted.isNotEmpty) _request(_wanted.last);
      }
    }
  }

  void _switch(_Section next) {
    if (_section == next) return;
    FocusScope.of(context).unfocus();
    // Both sections have their own scroll position. Keep the bounded local
    // metadata window so PageStorage can restore a deep list immediately.
    _stopBrowsing();
    setState(() {
      _section = next;
      _loading =
          next == _Section.google && _shown == 0 ||
          next == _Section.saved && !_savedKnown;
    });
    if (_loading) unawaited(_load(0));
  }

  Future<void> _favorite(FontFamilyEntry entry, int row) async {
    if (_busy || !_current(_owner)) return;
    final owner = _owner;
    final filters = (_catalogQuery, _script, _category, _order, _favorites);
    setState(() => _busy = true);
    try {
      await widget.catalog.favorite(entry.name, !entry.favorite);
      if (!_current(owner)) return;
      if (_favorites) {
        if (filters !=
            (_catalogQuery, _script, _category, _order, _favorites)) {
          // A different filter can have a different insertion point. Do
          // not reuse the previous list's ordinal in that result set.
          if (_section == _Section.google) {
            _reload();
          } else {
            _pages.clear();
            _total = _shown = 0;
          }
          return;
        }
        // Keep the remaining variable-height rows in place. Only the gap
        // at the end of this page and later pages need new local metadata.
        if (_section == _Section.google) _stopBrowsing();
        final affected = row ~/ _pageSize * _pageSize;
        _pages[affected]?.removeWhere((item) => item.name == entry.name);
        _pages.removeWhere((offset, _) => offset > affected);
        if (_total > 0) _total--;
        if (_shown > _total) _shown = _total;
      } else {
        for (final page in _pages.values) {
          final index = page.indexWhere((f) => f.name == entry.name);
          if (index < 0) continue;
          page[index] = (
            name: entry.name,
            category: entry.category,
            variants: entry.variants,
            favorite: !entry.favorite,
          );
          break;
        }
      }
    } on ReaderFontFailure {
      if (mounted && _current(owner)) {
        notify(context, context.l10n.fontCatalogError);
      }
    } finally {
      if (_current(owner)) setState(() => _busy = false);
    }
  }

  Future<void> _apply(ReaderFont font) async {
    if (_busy || widget.fonts.busy || !_current(_owner)) return;
    final owner = _owner;
    final route = ModalRoute.of(context);
    if (route?.isCurrent != true) return;
    setState(() => _busy = true);
    try {
      if (widget.fonts.active?.digest != font.digest) {
        await widget.fonts.use(font);
      }
      if (mounted &&
          _current(owner) &&
          route?.isCurrent == true &&
          identical(ModalRoute.of(context), route) &&
          Navigator.canPop(context)) {
        Navigator.pop(context);
      }
    } on ReaderFontFailure {
      if (mounted && _current(owner) && route?.isCurrent == true) {
        notify(context, context.l10n.fontApplyError);
      }
    } finally {
      if (_current(owner)) setState(() => _busy = false);
    }
  }

  Future<T?> _sheet<T>(Widget child) async {
    final owner = _owner;
    final result = await sheet<T>(
      context,
      Builder(
        builder: (context) {
          final route = ModalRoute.of(context);
          if (!_current(owner)) {
            _dismiss(route);
            return const SizedBox.shrink();
          }
          _childRoute = route;
          return child;
        },
      ),
    );
    if (!_current(owner)) return null;
    _childRoute = null;
    return result;
  }

  Future<void> _showFamily(
    String family,
    List<String> variants, {
    SavedFace? local,
  }) async {
    if (_busy ||
        widget.fonts.busy ||
        !_current(_owner) ||
        variants.isEmpty ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    FocusScope.of(context).unfocus();
    final owner = _owner;
    final private = _incognito;
    final section = _section;
    final position = _list.positions.length == 1 ? _list.position : null;
    final offset = position?.pixels;
    final revision = _revision;
    bool current() => _current(owner) && _incognito == private;
    final selected = await _sheet<ReaderFont>(
      _Specimen(
        family: family,
        variants: variants,
        catalog: widget.catalog,
        script: _section == _Section.saved ? '' : _script,
        saved: local != null && local.variant.isEmpty
            ? [local]
            : _saved.where((face) => face.family == family).toList(),
        fonts: widget.fonts,
        compared: _compared,
        preferred:
            local?.variant ??
            (_lastStyle?.$1 == family ? _lastStyle?.$2 : null),
        onStyle: (variant) {
          if (current()) _lastStyle = (family, variant);
        },
        previews: _previews,
        current: current,
        onDownloading: (variant) {
          if (!_current(owner)) return;
          setState(() {
            _busy = variant != null;
            _downloadingStyle = variant == null ? null : (family, variant);
          });
        },
        onSaved: (face) {
          if (!_current(owner)) return;
          _previews.remove(face.family, face.variant);
          // Publishing replaces both the style and any earlier entry for
          // the same file. A stale alias would delete the new face too.
          setState(
            () => _setSaved([
              for (final item in _saved)
                if (item.font.digest != face.font.digest &&
                    (item.family != face.family ||
                        item.variant != face.variant))
                  item,
              face,
            ]),
          );
        },
      ),
    );
    if (!current()) return;
    if (selected != null) {
      await _apply(selected);
    } else if (position != null && offset != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!current() ||
            section != _section ||
            revision != _revision ||
            ModalRoute.isCurrentOf(context) != true ||
            _list.positions.length != 1 ||
            !identical(position, _list.position) ||
            !position.hasContentDimensions ||
            position.isScrollingNotifier.value) {
          return;
        }
        final target = offset.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((target - position.pixels).abs() > .5) {
          position.jumpTo(target.toDouble());
        }
      });
    }
  }

  Widget _filter(
    String label,
    String current,
    Map<String, String> values,
    ValueChanged<String> change,
  ) {
    final owner = _owner;
    return PopupMenuButton<String>(
      tooltip: label,
      initialValue: current,
      onSelected: (value) {
        if (!_current(owner) || value == current) return;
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
  }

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
    final scripts = _scripts;
    final selected = await _sheet<String>(
      ListView.builder(
        itemCount: scripts.length + 1,
        itemBuilder: (context, index) {
          final code = index == 0 ? '' : scripts[index - 1];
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

  Widget _searchBox(TextEditingController controller, {bool mine = false}) {
    final s = context.l10n;
    void update() {
      if (mine) {
        if (_list.hasClients && _list.offset > 0) _list.jumpTo(0);
        setState(() {});
      } else if (controller.text.trim() != _catalogQuery) {
        _reload(typing: controller.text.trim().isNotEmpty);
      } else {
        // Whitespace can change clear-button visibility without changing
        // the catalog query or invalidating the current page.
        setState(() {});
      }
    }

    return TextField(
      controller: controller,
      maxLength: 100,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      textInputAction: TextInputAction.search,
      onChanged: (_) => update(),
      onSubmitted: (_) {
        if (!mine && _timer?.isActive == true) {
          _timer?.cancel();
          unawaited(_load(0));
        }
      },
      onTapOutside: (_) => FocusScope.of(context).unfocus(),
      decoration: InputDecoration(
        counterText: '',
        prefixIcon: const Icon(Icons.search_rounded),
        hintText: s.readerFontHint,
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: s.clearSearch,
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  controller.clear();
                  update();
                },
              ),
        isDense: true,
      ),
    );
  }

  Widget _header(BuildContext context, Map<String, String> categories) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _searchBox(_search),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              if (_favorites || _script.isNotEmpty || _category.isNotEmpty)
                IconButton(
                  tooltip: s.clearFilters,
                  icon: const Icon(Icons.filter_alt_off_outlined),
                  onPressed: () {
                    _favorites = false;
                    _script = _category = '';
                    _reload();
                  },
                ),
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
                ...categories,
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
        Text(
          s.readingFlowFontPrivacy,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: Space.sm),
      ],
    );
  }

  Widget _savedRow(SavedFace row) {
    final s = context.l10n;
    final active = widget.fonts.active?.digest == row.font.digest;
    final owner = _owner;
    final enabled = !_busy && !_loading && !widget.fonts.busy;
    bool current() =>
        _current(owner) &&
        _section == _Section.saved &&
        !_loading &&
        _saved.contains(row);
    return ListTile(
      key: ValueKey((row.family, row.variant, row.font.digest)),
      contentPadding: EdgeInsets.zero,
      selected: active,
      leading: IconButton(
        tooltip: s.fontPreview,
        icon: const Icon(Icons.visibility_outlined),
        onPressed: enabled
            ? () {
                if (!current()) return;
                _showFamily(
                  row.family,
                  row.variant.isEmpty
                      ? [row.variant]
                      : _offline[row.family]!.keys.toList(growable: false),
                  local: row,
                );
              }
            : null,
      ),
      title: Text(
        row.family,
        textDirection: context.labelDirection(row.family),
      ),
      subtitle: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            s.communityPair(
              _style(s, row.variant),
              s.pluginSize(s.formatNumber(row.font.size)),
            ),
          ),
          if (active) ...[
            Text(s.readingFlowActiveFont),
            Text(
              s.readerFontExample,
              textDirection: context.labelDirection(s.readerFontExample),
              style: TextStyle(fontFamily: row.font.family),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ],
      ),
      onTap: enabled
          ? () {
              if (current()) _apply(row.font);
            }
          : null,
      trailing: IconButton(
        tooltip: s.deleteFont,
        icon: const Icon(Icons.delete_outline_rounded),
        onPressed: !enabled
            ? null
            : () async {
                final removed = await ReaderFontChoice.confirmRemoval(
                  context,
                  widget.fonts,
                  row.font,
                  fromLibrary: true,
                  current: current,
                );
                if (_current(owner) && removed) {
                  for (final face in _saved) {
                    if (face.font.digest == row.font.digest) {
                      _previews.remove(face.family, face.variant);
                    }
                  }
                  _compared.remove(row.font.digest);
                  setState(
                    () => _setSaved([
                      for (final face in _saved)
                        if (face.font.digest != row.font.digest) face,
                    ]),
                  );
                }
              },
      ),
    );
  }

  Widget _familyRow(
    FontFamilyEntry row,
    int index,
    Map<String, String> categories,
  ) {
    final s = context.l10n;
    final saved = _offline[row.name];
    final count = saved == null
        ? 0
        : row.variants.where(saved.containsKey).length;
    final digest = widget.fonts.active?.digest;
    final active =
        digest != null &&
        saved != null &&
        row.variants.any((variant) => saved[variant]?.digest == digest);
    return ListTile(
      key: ValueKey(row.name),
      selected: active,
      contentPadding: EdgeInsets.zero,
      title: Text(row.name, textDirection: context.labelDirection(row.name)),
      subtitle: Text(
        [
          categories[row.category] ?? row.category,
          if (count > 0) s.readingFlowOfflineStyles(count, row.variants.length),
          if (active) s.readingFlowActiveFont,
        ].join('\n'),
      ),
      leading: IconButton(
        tooltip: row.favorite ? s.bookUnfavorite : s.bookFavorite,
        onPressed: _busy ? null : () => _favorite(row, index),
        icon: Icon(
          row.favorite ? Icons.star_rounded : Icons.star_border_rounded,
        ),
      ),
      trailing: count > 0 && count == row.variants.length
          ? Icon(Icons.offline_pin_outlined, semanticLabel: s.downloaded)
          : Icon(Icons.visibility_outlined, semanticLabel: s.fontPreview),
      onTap: _busy || widget.fonts.busy || row.variants.isEmpty
          ? null
          : () => _showFamily(row.name, row.variants),
    );
  }

  Widget _catalogRow(int index, Map<String, String> categories) {
    final offset = index ~/ _pageSize * _pageSize;
    final rows = _pages[offset];
    if (rows != null && index - offset < rows.length) {
      if (_visiblePage != offset) {
        _visiblePage = offset;
        _pages.remove(offset);
        _pages[offset] = rows;
      }
      return _familyRow(rows[index - offset], index, categories);
    }
    if (_failedOffset == offset) {
      if (index == offset) {
        return TextButton(
          onPressed: () => _load(offset),
          child: Text(context.l10n.retry),
        );
      }
    } else {
      _request(offset);
    }
    // Keep the viewport stable while reloading evicted local metadata.
    return const SizedBox(height: 72);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final mine = _section == _Section.saved;
    final owner = _owner;
    final categories = _categories(s);
    final query = _savedSearch.text.trim().toLowerCase();
    final active = widget.fonts.active?.digest;
    final hasCurrent =
        mine &&
        active != null &&
        _saved.any((face) => face.font.digest == active);
    final currentOnly = hasCurrent && _currentOnly;
    final saved = currentOnly
        ? _saved
              .where((face) => face.font.digest == active)
              .toList(growable: false)
        : !mine || query.isEmpty
        ? _ordered
        : _ordered
              .where((face) {
                final family = face.family.toLowerCase();
                return family.contains(query) ||
                    face.font.name.toLowerCase().contains(query) ||
                    '$family ${face.variant}'.contains(query) ||
                    '$family ${_style(s, face.variant)}'.toLowerCase().contains(
                      query,
                    );
              })
              .toList(growable: false);
    final count = mine ? saved.length : _shown;
    final hasFooter =
        _loading || _busy || _failed || count == 0 || (!mine && count < _total);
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
                  key: PageStorageKey((_listSlot, _owner, _section)),
                  controller: _list,
                  padding: const EdgeInsets.fromLTRB(
                    Space.page,
                    0,
                    Space.page,
                    Space.xl,
                  ),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  itemCount: count + (hasFooter ? 2 : 1),
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      final transfer = _downloadingStyle;
                      return mine
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                ReaderFontChoice(
                                  fonts: widget.fonts,
                                  enabled: !_busy,
                                  onImported: () {
                                    if (_current(owner) &&
                                        _section == _Section.saved) {
                                      // A pre-import read at the same offset must
                                      // not consume the queued refresh in finally.
                                      _stopBrowsing();
                                      setState(() {
                                        _savedKnown = false;
                                        _loading = true;
                                      });
                                      unawaited(_load(0));
                                    }
                                  },
                                ),
                                Text(
                                  s.fontLimits,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                if (!_loading &&
                                    !_failed &&
                                    !_busy &&
                                    _saved.isNotEmpty &&
                                    _savedBytes != null)
                                  Text(
                                    s.communityPair(
                                      s.fontMine,
                                      s.pluginSize(
                                        s.formatNumber(_savedBytes!),
                                      ),
                                    ),
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge,
                                  ),
                                const Divider(),
                                if (transfer != null) ...[
                                  Text(transfer.$1),
                                  Text(_style(s, transfer.$2)),
                                  const LoadingBar(),
                                ],
                                if (_saved.length > 1 || currentOnly)
                                  Wrap(
                                    spacing: Space.sm,
                                    runSpacing: Space.xs,
                                    children: [
                                      if (hasCurrent)
                                        FilterChip(
                                          label: Text(s.readingFlowActiveFont),
                                          selected: currentOnly,
                                          onSelected: (value) {
                                            FocusScope.of(context).unfocus();
                                            setState(
                                              () => _currentOnly = value,
                                            );
                                          },
                                        ),
                                      if (_saved.length > 1)
                                        FilterChip(
                                          label: Text(
                                            s.libraryCareDriveLargest,
                                          ),
                                          selected: _largest,
                                          onSelected: currentOnly
                                              ? null
                                              : (value) {
                                                  setState(() {
                                                    _largest = value;
                                                    _orderSaved();
                                                  });
                                                },
                                        ),
                                    ],
                                  ),
                                if (!currentOnly &&
                                    (_saved.isNotEmpty ||
                                        _savedSearch.text.isNotEmpty))
                                  _searchBox(_savedSearch, mine: true),
                              ],
                            )
                          : _header(context, categories);
                    }
                    if (index <= count) {
                      return mine
                          ? _savedRow(saved[index - 1])
                          : _catalogRow(index - 1, categories);
                    }
                    if (_loading || _busy) {
                      return const LoadingBar();
                    }
                    if (_failed) {
                      return Column(
                        children: [
                          Text(s.fontCatalogError),
                          TextButton(
                            onPressed: () => _load(_failedOffset ?? _shown),
                            child: Text(s.retry),
                          ),
                        ],
                      );
                    }
                    if (count == 0) {
                      return Padding(
                        padding: const EdgeInsets.all(Space.lg),
                        child: Text(
                          mine && query.isEmpty
                              ? s.fontEmpty
                              : s.noMatchesFound,
                          textAlign: TextAlign.center,
                        ),
                      );
                    }
                    return TextButton(
                      onPressed: () => _load(_shown),
                      child: Text(s.more),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

typedef _PreviewKey = (String, String, String);

/// Keep samples within the current browser and profile. The image cache
/// otherwise retains decoded PNGs after their compressed bytes are forgotten.
class _PreviewWindow {
  static const _budget = 1024 * 1024;
  final _images = <_PreviewKey, Uint8List>{};
  ({
    Object owner,
    _PreviewKey key,
    Future<Uint8List?> result,
    Future<void> Function()? cancel,
  })?
  _pending;
  int generation = 0;
  int _bytes = 0;

  Uint8List? cached(_PreviewKey key) {
    final image = _images.remove(key);
    if (image != null) _images[key] = image;
    return image;
  }

  Future<Uint8List?> read(FontCatalog catalog, _PreviewKey key, Object owner) {
    final image = cached(key);
    if (image != null) return Future.value(image);
    final pending = _pending;
    if (pending != null) {
      if (pending.key == key && identical(pending.owner, owner)) {
        return pending.result;
      }
      _cancel();
    }
    final transfer = catalog is CancellableFontPreviews
        ? catalog.previewRequest(key.$1, key.$2, key.$3)
        : null;
    late final Future<Uint8List?> request;
    request =
        Future<Uint8List?>.sync(
              () => transfer?.result ?? catalog.preview(key.$1, key.$2, key.$3),
            )
            .then((bytes) {
              if (bytes == null || !identical(_pending?.result, request)) {
                return null;
              }
              final size = bytes.buffer.lengthInBytes;
              if (size <= _budget) {
                while (_images.length >= 8 || _bytes + size > _budget) {
                  _drop(_images.keys.first);
                }
                _bytes += size;
                _images[key] = bytes;
              }
              return bytes;
            })
            .whenComplete(() {
              if (identical(_pending?.result, request)) _pending = null;
            });
    _pending = (
      owner: owner,
      key: key,
      result: request,
      cancel: transfer?.cancel,
    );
    return request;
  }

  void _drop(_PreviewKey key) {
    final image = _images.remove(key);
    if (image == null) return;
    _bytes -= image.buffer.lengthInBytes;
    unawaited(MemoryImage(image).evict());
  }

  // Only a decode failure invalidates cached bytes. A retry must leave
  // other writing systems and any newer sample for this key alone.
  void reject(_PreviewKey key, Uint8List image) {
    if (identical(_images[key], image)) _drop(key);
  }

  void remove(String family, String variant) {
    final active = _pending?.key;
    if (active != null && active.$1 == family && active.$2 == variant) {
      _cancel();
    }
    for (final key in _images.keys.toList()) {
      if (key.$1 != family || key.$2 != variant) continue;
      _drop(key);
    }
  }

  // The previous sheet may finish closing after a new one has opened the
  // exact same style. Only its own transfer should be stopped.
  void detach(Object owner) {
    if (identical(_pending?.owner, owner)) _cancel();
  }

  void _cancel() {
    final stop = _pending?.cancel;
    _pending = null;
    // Drop ownership before contacting the engine. A late reply cannot
    // refill the window, even on a legacy catalog or a lost cancellation.
    if (stop != null) unawaited(stop().onError<ReaderFontFailure>((_, _) {}));
  }

  void clear() {
    generation++;
    _cancel();
    for (final key in _images.keys.toList()) {
      _drop(key);
    }
  }
}

class _Specimen extends StatefulWidget {
  const _Specimen({
    required this.family,
    required this.variants,
    required this.catalog,
    required this.script,
    required this.saved,
    required this.fonts,
    required this.compared,
    required this.preferred,
    required this.onStyle,
    required this.current,
    required this.onDownloading,
    required this.onSaved,
    required this.previews,
  });
  final String family;
  final List<String> variants;
  final FontCatalog catalog;
  final String script;
  final List<SavedFace> saved;
  final ReaderFonts fonts;
  final Set<String> compared;
  String? get active => fonts.active?.digest;
  final String? preferred;
  final ValueChanged<String> onStyle;
  final bool Function() current;
  final ValueChanged<String?> onDownloading;
  final ValueChanged<SavedFace> onSaved;
  final _PreviewWindow previews;

  @override
  State<_Specimen> createState() => _SpecimenState();
}

enum _Transfer { idle, downloading, stopping, cannotStop, cancelled, failed }

class _SpecimenState extends State<_Specimen> with WidgetsBindingObserver {
  final _previewOwner = Object();
  late String _variant;
  String? _lastSavedStyle;
  Future<Uint8List?>? _image;
  int _ticket = 0;
  bool _previewStopped = false;
  bool _comparing = false, _localFailed = false;
  _Transfer _transfer = _Transfer.idle;
  Future<void> Function()? _stop;
  bool get _downloading => switch (_transfer) {
    _Transfer.downloading || _Transfer.stopping || _Transfer.cannotStop => true,
    _ => false,
  };
  late final _styles = {
    for (final item in widget.saved)
      if (widget.variants.contains(item.variant)) item.variant: item.font,
  };
  ReaderFont? get _saved => _styles[_variant];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final preferred = widget.preferred;
    _lastSavedStyle = _styles.containsKey(preferred)
        ? preferred
        : _styles.entries
                  .where((item) => item.value.digest == widget.active)
                  .firstOrNull
                  ?.key ??
              _styles.keys.firstOrNull;
    _variant = preferred != null && widget.variants.contains(preferred)
        ? preferred
        : _lastSavedStyle ??
              (widget.variants.contains('400') ? '400' : widget.variants.first);
    _reusePreview();
  }

  _PreviewKey get _key => (widget.family, _variant, widget.script);

  // Browsing, changing a weight and returning from a sheet are local. Only
  // the explicit sample action below can start a provider request.
  void _reusePreview() {
    if (_saved != null) _lastSavedStyle = _variant;
    final cached = _saved == null ? widget.previews.cached(_key) : null;
    _image = cached == null ? null : Future.value(cached);
    _previewStopped = _localFailed = false;
  }

  void _selectStyle(String? variant) {
    if (!mounted ||
        !widget.current() ||
        _downloading ||
        _comparing ||
        variant == null ||
        variant == _variant ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _detachPreview();
    widget.onStyle(variant);
    setState(() {
      _variant = variant;
      _transfer = _Transfer.idle;
      _reusePreview();
    });
  }

  Future<void> _compare(ReaderFont face, ReaderFontRepository local) async {
    if (_comparing ||
        _downloading ||
        widget.fonts.busy ||
        !widget.current() ||
        ModalRoute.isCurrentOf(context) != true ||
        face != _saved) {
      return;
    }
    final ticket = ++_ticket;
    bool current() =>
        mounted &&
        ticket == _ticket &&
        widget.current() &&
        ModalRoute.isCurrentOf(context) == true &&
        face == _saved;
    setState(() {
      _comparing = true;
      _localFailed = false;
    });
    try {
      // Register this verified local face only on demand. ReaderFonts.use
      // remains the sole path for applying it to the reader.
      await local.activate(face, current: current);
      if (current()) widget.compared.add(face.digest);
    } on ReaderFontFailure {
      if (current()) _localFailed = true;
    } finally {
      if (mounted && ticket == _ticket) setState(() => _comparing = false);
    }
  }

  void _detachPreview() {
    _ticket++;
    widget.previews.detach(_previewOwner);
  }

  // The browser drops its preview window on these events. A completed
  // FutureBuilder also holds the PNG until the sheet releases its future.
  void _releaseSample() {
    if (_image == null) return;
    _detachPreview();
    setState(() {
      _image = null;
      _previewStopped = false;
    });
  }

  @override
  void didHaveMemoryPressure() => _releaseSample();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _releaseSample();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _detachPreview();
    super.dispose();
  }

  void _stopPreview(int ticket) {
    if (!mounted || ticket != _ticket || !widget.current() || _downloading) {
      return;
    }
    _detachPreview();
    setState(() {
      _previewStopped = true;
      _image = Future.value();
    });
  }

  Future<Uint8List?> _preview() async {
    final ticket = ++_ticket;
    final key = _key;
    final cache = widget.previews;
    final generation = cache.generation;
    final cached = cache.cached(key);
    if (cached != null) return cached;
    if (!mounted ||
        ticket != _ticket ||
        !widget.current() ||
        ModalRoute.isCurrentOf(context) != true ||
        _downloading ||
        _saved != null) {
      return null;
    }
    if (generation != cache.generation) {
      _previewStopped = true;
      return null;
    }
    try {
      final bytes = await cache.read(widget.catalog, key, _previewOwner);
      if (!mounted || !widget.current() || ticket != _ticket) return null;
      if (bytes == null || generation != cache.generation) {
        _previewStopped = true;
        return null;
      }
      return bytes;
    } on ReaderFontFailure {
      return null;
    }
  }

  Future<void> _cancel() async {
    final stop = _stop;
    if (stop == null ||
        _transfer != _Transfer.downloading ||
        !widget.current() ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() => _transfer = _Transfer.stopping);
    try {
      await stop();
    } on ReaderFontFailure {
      if (mounted && widget.current() && identical(stop, _stop)) {
        setState(() => _transfer = _Transfer.cannotStop);
      }
    }
  }

  Future<void> _download(String variant) async {
    if (!mounted ||
        variant != _variant ||
        _downloading ||
        _saved != null ||
        !widget.current() ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final catalog = widget.catalog;
    final family = widget.family;
    final onSaved = widget.onSaved;
    final onDownloading = widget.onDownloading;
    final current = widget.current;
    _detachPreview();
    _reusePreview();
    widget.onStyle(variant);
    onDownloading(variant);
    try {
      final request = catalog is CancellableFontCatalog
          ? catalog.downloadRequest(family, variant)
          : null;
      setState(() {
        _transfer = _Transfer.downloading;
        _stop = request?.cancel;
      });
      final font = await (request?.result ?? catalog.download(family, variant));
      if (!current()) return;
      if (font == null) {
        if (mounted) setState(() => _transfer = _Transfer.cancelled);
        return;
      }
      // Dismissing a running download never applies the resulting face.
      onSaved((family: family, variant: variant, font: font));
      // Another route can temporarily cover this sheet. Update the local
      // choice even then, leaving Apply to an explicit tap on return.
      if (!mounted || ModalRoute.of(context)?.isActive != true) return;
      setState(() {
        _transfer = _Transfer.idle;
        _styles.removeWhere((_, saved) => saved.digest == font.digest);
        _styles[variant] = font;
        _reusePreview();
      });
    } on ReaderFontFailure {
      if (mounted && current()) setState(() => _transfer = _Transfer.failed);
    } finally {
      _stop = null;
      onDownloading(null);
    }
  }

  void _loadSample(int ticket, {Uint8List? rejected}) {
    // The first tap advances the ticket synchronously. A queued retry from
    // an older error must never start a request for the newly selected face.
    if (!mounted ||
        ticket != _ticket ||
        !widget.current() ||
        _downloading ||
        _saved != null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (rejected != null) widget.previews.reject(_key, rejected);
    widget.onStyle(_variant);
    setState(() {
      _previewStopped = false;
      _image = _preview();
    });
  }

  Widget _previewError(AppStrings s, int ticket, {Uint8List? rejected}) {
    final saved = _lastSavedStyle;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(_previewStopped ? s.cancelled : s.fontPreviewError),
        ),
        TextButton(
          onPressed: _downloading
              ? null
              : () => _loadSample(ticket, rejected: rejected),
          child: Text(
            _previewStopped
                ? s.readingFlowFontPreviewRequest
                : s.readingFlowRetryFontPreview,
          ),
        ),
        if (saved != null && !_downloading)
          OutlinedButton.icon(
            onPressed: () {
              if (ticket == _ticket) _selectStyle(saved);
            },
            icon: const Icon(Icons.offline_pin_outlined),
            label: Text(s.readingFlowShowSavedFontStyle(_style(s, saved))),
          ),
      ],
    );
  }

  Widget _localPreview(BuildContext context, ReaderFont face) {
    final s = context.l10n;
    if (face.digest == widget.active || widget.compared.contains(face.digest)) {
      final gate = SecurityScope.maybeOf(context);
      final reading = ReadingScope.maybeOf(context);
      if (!widget.current() || gate?.sealed == true) {
        return const SizedBox.shrink();
      }
      return _FontComparison(
        key: ValueKey((
          face.digest,
          widget.active,
          widget.fonts,
          reading,
          reading?.incognito,
          gate,
          gate?.coverSession,
        )),
        face: face,
        fonts: widget.fonts,
        family: widget.family,
      );
    }
    final local = widget.fonts.catalog;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(s.readingFlowFontLocal),
        if (_comparing)
          const LoadingBar()
        else if (local case final ReaderFontRepository repository) ...[
          if (_localFailed)
            Semantics(
              liveRegion: true,
              child: Text(s.readingFlowFontLocalError),
            ),
          OutlinedButton.icon(
            onPressed: () => _compare(face, repository),
            icon: Icon(
              _localFailed ? Icons.refresh_rounded : Icons.compare_rounded,
            ),
            label: Text(_localFailed ? s.retry : s.readingFlowFontCompare),
          ),
        ] else
          Text(s.fontPreviewError),
      ],
    );
  }

  Widget _remotePreview(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final image = _image;
    final ticket = _ticket;
    if (image == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(s.readingFlowFontPrivacy, style: theme.textTheme.bodySmall),
          if (!_downloading)
            OutlinedButton.icon(
              onPressed: () => _loadSample(ticket),
              icon: const Icon(Icons.visibility_outlined),
              label: Text(s.readingFlowFontPreviewRequest),
            ),
        ],
      );
    }
    return FutureBuilder<Uint8List?>(
      key: ValueKey(ticket),
      future: image,
      builder: (context, snapshot) {
        if (_previewStopped ||
            (snapshot.connectionState == ConnectionState.done &&
                !snapshot.hasData)) {
          return _previewError(s, ticket);
        }
        if (!snapshot.hasData) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                height: 48,
                child: Center(child: LoadingSpinner()),
              ),
              if (!_downloading)
                TextButton(
                  onPressed: () => _stopPreview(ticket),
                  child: Text(s.readingFlowCancelPreview),
                ),
            ],
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(s.readingFlowFontSpecimen, style: theme.textTheme.labelLarge),
            Image.memory(
              snapshot.data!,
              height: 96,
              fit: BoxFit.contain,
              filterQuality: FilterQuality.low,
              color: theme.colorScheme.onSurface,
              colorBlendMode: BlendMode.srcIn,
              semanticLabel: s.fontPreview,
              errorBuilder: (_, _, _) =>
                  _previewError(s, ticket, rejected: snapshot.data),
            ),
            Text(
              s.readingFlowFontCompareHint,
              style: theme.textTheme.bodySmall,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<ReaderFont>(
    onPopInvokedWithResult: (popped, _) {
      if (popped) _detachPreview();
    },
    child: _specimen(context),
  );

  Widget _specimen(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final face = _saved;
    final variant = _variant;
    return SingleChildScrollView(
      padding: Space.sheet,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.family,
            style: theme.textTheme.titleLarge,
            textDirection: context.labelDirection(widget.family),
          ),
          const SizedBox(height: Space.md),
          DropdownButtonFormField<String>(
            initialValue: _variant,
            decoration: InputDecoration(labelText: s.fontStyle),
            isExpanded: true,
            items: [
              for (final v in widget.variants)
                DropdownMenuItem(
                  value: v,
                  child: Row(
                    spacing: Space.sm,
                    children: [
                      Flexible(
                        child: Text(
                          _style(s, v),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (_styles.containsKey(v))
                        Icon(
                          Icons.offline_pin_outlined,
                          semanticLabel: s.downloaded,
                        ),
                    ],
                  ),
                ),
            ],
            onChanged: _downloading || _comparing || widget.variants.length == 1
                ? null
                : _selectStyle,
          ),
          const SizedBox(height: Space.sm),
          Card.filled(
            child: Padding(
              padding: const EdgeInsets.all(Space.md),
              child: face == null
                  ? _remotePreview(context)
                  : _localPreview(context, face),
            ),
          ),
          if (_downloading) const LoadingBar(),
          if (_transfer == _Transfer.cancelled)
            Semantics(liveRegion: true, child: Text(s.cancelled)),
          if (_transfer == _Transfer.failed ||
              _transfer == _Transfer.cannotStop)
            Semantics(
              liveRegion: true,
              child: Text(
                _transfer == _Transfer.failed
                    ? s.fontDownloadError
                    : s.fontCancelUnavailable,
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (face == null)
            Text(s.fontLimits, style: theme.textTheme.bodySmall),
          const SizedBox(height: Space.md),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: Space.sm,
            runSpacing: Space.sm,
            children: [
              TextButton(
                onPressed: () {
                  if (ModalRoute.isCurrentOf(context) == true) {
                    Navigator.pop(context);
                  }
                },
                child: Text(_downloading ? s.close : s.cancel),
              ),
              if (_downloading && _stop != null)
                OutlinedButton.icon(
                  onPressed: _transfer == _Transfer.downloading
                      ? _cancel
                      : null,
                  icon: const Icon(Icons.stop_rounded),
                  label: Text(s.cancelDownload),
                )
              else if (!_downloading)
                FilledButton.icon(
                  icon: Icon(
                    face == null ? Icons.download_rounded : Icons.check_rounded,
                  ),
                  label: Text(
                    face != null
                        ? s.apply
                        : _transfer == _Transfer.failed
                        ? s.retry
                        : s.download,
                  ),
                  onPressed: _comparing
                      ? null
                      : face == null
                      ? () => _download(variant)
                      : () {
                          if (mounted &&
                              variant == _variant &&
                              face == _saved &&
                              widget.current() &&
                              ModalRoute.isCurrentOf(context) == true) {
                            widget.onStyle(variant);
                            Navigator.pop(context, face);
                          }
                        },
                ),
            ],
          ),
        ],
      ),
    );
  }
}
