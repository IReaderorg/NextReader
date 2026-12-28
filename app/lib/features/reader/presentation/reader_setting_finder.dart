part of 'preferences_sheet.dart';

// Keep only visited tabs and the editors that own transient state. In
// particular, switching to a result must not reset a font search or preset.
class _KeepSettings extends StatefulWidget {
  const _KeepSettings({required this.child});
  final Widget child;

  @override
  State<_KeepSettings> createState() => _KeepSettingsState();
}

class _KeepSettingsState extends State<_KeepSettings>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

class _SettingList {
  final scroll = ScrollController();
  final _nodes = <FocusNode>[];
  int _count = 0;
  List<Widget>? rows;

  void prepare(int count) {
    _count = count;
    while (_nodes.length < count) {
      _nodes.add(FocusNode(skipTraversal: true));
    }
  }

  List<Widget> attach(List<Widget> items) {
    rows = items;
    prepare(items.length);
    return [
      for (final (i, row) in items.indexed)
        if (row is Divider || (row is SizedBox && row.child == null))
          row
        else
          Focus(focusNode: _nodes[i], includeSemantics: false, child: row),
    ];
  }

  void dispose() {
    scroll.dispose();
    for (final node in _nodes) {
      node.dispose();
    }
  }

  // Rows have variable heights. Advance past the last laid-out row towards
  // the target, then align its actual top. Never assume a fixed tile size.
  Future<void> reveal(
    int index,
    String? detail,
    bool Function() current,
  ) async {
    final count = _count;
    double? lastJump;
    for (var pass = 0; pass <= count && current(); pass++) {
      if (scroll.positions.length != 1 || count != _count) return;
      final position = scroll.position;
      if (!position.hasContentDimensions) return;
      // A lazy list may revise its estimated extent after laying out the
      // last row. Correct only our own jump, never a user's scroll.
      if (position.outOfRange && position.pixels == lastJump) {
        lastJump = position.pixels.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        scroll.jumpTo(lastJump);
        await WidgetsBinding.instance.endOfFrame;
        continue;
      }
      if (position.isScrollingNotifier.value) return;
      final row = _nodes[index];
      final target = row.context;
      if (target != null && target.mounted && row.parent != null) {
        // The finder keeps the caret in the field. Scroll only the obscured
        // edge of a result, even if the keyboard just resized the viewport.
        if (rows == null) {
          final box = target.findRenderObject();
          if (box is! RenderBox || !box.attached || !box.hasSize) return;
          final top = RenderAbstractViewport.of(box)
              .getOffsetToReveal(box, 0)
              .offset;
          if (top < position.pixels ||
              box.size.height > position.viewportDimension) {
            await position.ensureVisible(box);
          } else if (top + box.size.height >
              position.pixels + position.viewportDimension) {
            await position.ensureVisible(box, alignment: 1);
          }
          return;
        }
        // Expand any collapsed section card inside this row when revealing
        // a matched section or nested setting from search.
        var expandedAny = false;
        void expandCards(Element element) {
          if (element is StatefulElement &&
              element.state is CollapsibleSettingsCardState) {
            final card = element.state as CollapsibleSettingsCardState;
            if (!card.expanded) {
              card.expand();
              expandedAny = true;
            }
          }
          element.visitChildElements(expandCards);
        }

        target.visitChildElements(expandCards);
        if (expandedAny) {
          await WidgetsBinding.instance.endOfFrame;
          if (!current() || !target.mounted) return;
        }
        // A grouped control (for example typography) can fill several screens.
        // Look only inside this mounted group for its visible subheading.
        BuildContext? heading;
        void locate(Element element) {
          if (heading != null) return;
          final child = element.widget;
          // Sliders render a localized value alongside the label or an
          // icon with a tooltip. Match the control before its descendants.
          if (child is ReaderOptionSlider && child.label == detail ||
              child is Text && child.data == detail) {
            heading = element;
          } else {
            element.visitChildElements(locate);
          }
        }

        if (detail != null) target.visitChildElements(locate);
        row.requestFocus();
        await position.ensureVisible((heading ?? target).findRenderObject()!);
        return;
      }
      var distance = count;
      double? offset;
      for (var i = 0; i < count; i++) {
        final node = _nodes[i];
        if ((i - index).abs() >= distance || node.parent == null) continue;
        final context = node.context;
        if (context == null || !context.mounted) continue;
        final box = context.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final viewport = RenderAbstractViewport.of(box);
        final top = viewport.getOffsetToReveal(box, 0).offset;
        offset = i < index
            ? top + box.size.height
            : top - position.viewportDimension;
        distance = (i - index).abs();
      }
      if (offset == null) return;
      final next = offset.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((position.pixels - next).abs() < .5) return;
      lastJump = next;
      scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
    }
  }
}

typedef _SettingHit = ({int tab, List<String> labels});

extension _ReaderSettingsSearch on _PreferencesSheetState {
  List<String> _labels(BuildContext context, Widget row) {
    final s = context.l10n;
    final item = row is _KeepSettings ? row.child : row;
    if (item is CollapsibleSettingsCard) {
      return item.searchLabels.isNotEmpty ? item.searchLabels : [item.title];
    }
    if (item is ReadingControlTray) {
      final found = <String>[];
      void collect(Widget node) {
        if (node is Column) {
          for (final child in node.children) {
            collect(child);
          }
        } else {
          found.addAll(_labels(context, node));
        }
      }

      collect(item.child);
      return found;
    }
    if (item is ReaderTypeControls) {
      return [
        s.fontSize,
        s.font,
        s.typography,
        s.lineHeight,
        s.fontWeight,
        s.paragraphSpacing,
        s.paragraphIndent,
        s.optionsLetterSpacing,
        s.optionsReadingSpeed,
      ];
    }
    final label = switch (item) {
      SectionHeader(:final title) || ActionTile(:final title) => title,
      SwitchListTile(title: Text(:final data)) ||
      ListTile(title: Text(:final data)) ||
      Text(:final data) => data,
      _ => null,
    };
    if (label != null) {
      if (label == s.readerPresetFontKept) return const [];
      return [
        label,
        if (label == s.translationSettingsTitle) ...[
          s.readerTranslationOrigin,
          s.readerTranslationTarget,
        ],
      ];
    }
    final navigation = ReaderNavigationControls.searchLabels(context, item);
    if (navigation.contains(s.readerSeparateMargins)) {
      return [
        ...navigation,
        if (widget.settings.readerOptions.separateMargins) ...[
          s.readerLeftMargin,
          s.readerRightMargin,
          s.readerTopMargin,
          s.readerBottomMargin,
        ] else ...[
          s.readerHorizontalMargin,
          s.readerVerticalMargin,
        ],
        s.readerContentTop,
        s.readerContentBottom,
      ];
    }
    if (navigation.isNotEmpty) return navigation;
    return ReaderAppearanceControls.searchLabels(context, item);
  }

  Future<void> _findSetting(BuildContext context) async {
    final host = ModalRoute.of(context);
    if (_finding || host?.isCurrent != true) return;
    final owner = widget.settings;
    final tabs = DefaultTabController.of(context);
    final names = _tabNames(context.l10n);
    final s = context.l10n;
    final previous = FocusManager.instance.primaryFocus;
    // Read lightweight row configurations once. No tab is mounted and the
    // font catalogue, previews and provider editors do not participate.
    final hits = <_SettingHit>[];
    for (var tab = 0; tab < _lists.length; tab++) {
      for (final row in _lists[tab].rows ?? _rows(context, tab)) {
        final labels = _labels(context, row);
        if (labels.isNotEmpty) hits.add((tab: tab, labels: labels));
      }
    }
    hits.add((
      tab: 3,
      labels: [
        s.readerFonts,
        s.readerFontHint,
        if (owner.fonts?.catalog != null) ...[
          s.fontBuiltIn,
          s.fontGoogle,
          s.fontMine,
        ],
      ],
    ));
    _finding = true;
    try {
      final result = await showDialog<(_SettingHit, String)>(
        context: context,
        animationStyle: _reduced || MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (_) => _SettingFinder(hits: hits, tabs: names),
      );
      bool current() =>
          context.mounted &&
          host?.isCurrent == true &&
          identical(widget.settings, owner) &&
          DefaultTabController.of(context) == tabs;
      if (!current()) return;
      if (result == null &&
          previous != null &&
          previous.context?.mounted == true &&
          previous.canRequestFocus &&
          previous.ancestors.contains(_sheetFocus)) {
        previous.requestFocus();
        return;
      }
      _sheetFocus.requestFocus();
      if (result == null) return;
      final (hit, label) = result;
      tabs.animateTo(hit.tab);
      if (hit.tab == 3) return;
      final list = _lists[hit.tab];
      do {
        await WidgetsBinding.instance.endOfFrame;
        if (!current() || tabs.index != hit.tab) return;
      } while (tabs.indexIsChanging && !list.scroll.hasClients);
      final rows = list.rows;
      if (rows == null) return;
      final index = rows.indexWhere(
        (item) => _labels(context, item).firstOrNull == hit.labels.first,
      );
      if (index >= 0) {
        await list.reveal(
          index,
          label == hit.labels.first ? null : label,
          () => current() && tabs.index == hit.tab,
        );
      }
    } finally {
      _finding = false;
    }
  }
}

class _SettingFinder extends StatefulWidget {
  const _SettingFinder({required this.hits, required this.tabs});
  final List<_SettingHit> hits;
  final List<String> tabs;

  @override
  State<_SettingFinder> createState() => _SettingFinderState();
}

class _SettingFinderState extends State<_SettingFinder> {
  final _field = FocusNode();
  final _input = TextEditingController();
  final _results = _SettingList();
  final _matches = <(_SettingHit, String)>[];
  String _query = '';
  int _active = 0;
  int _reveal = 0;
  double? _viewport;

  bool get _composing => !_input.value.composing.isCollapsed;

  @override
  void initState() {
    super.initState();
    _filter();
    _input.addListener(_edited);
  }

  @override
  void dispose() {
    _input.dispose();
    _field.dispose();
    _results.dispose();
    super.dispose();
  }

  void _filter() {
    _query = _input.text;
    final term = _query.trim().toLowerCase();
    _matches.clear();
    for (final hit in widget.hits) {
      final label = hit.labels
          .where((v) => v.toLowerCase().contains(term))
          .firstOrNull;
      if (label != null || widget.tabs[hit.tab].toLowerCase().contains(term)) {
        _matches.add((hit, label ?? hit.labels.first));
      }
    }
    _results.prepare(_matches.length);
    _active = 0;
    _reveal++;
  }

  void _edited() {
    // IMEs can commit a candidate without changing the text.
    if (_composing || _input.text == _query) return;
    if (_results.scroll.hasClients) _results.scroll.jumpTo(0);
    setState(_filter);
  }

  Future<void> _showActive() async {
    final ticket = ++_reveal;
    if (_matches.isEmpty) return;
    await WidgetsBinding.instance.endOfFrame;
    bool current() =>
        mounted && ticket == _reveal && ModalRoute.isCurrentOf(context) == true;
    if (current()) await _results.reveal(_active, null, current);
  }

  void _choose(int index) {
    if (!_composing &&
        index < _matches.length &&
        ModalRoute.isCurrentOf(context) == true) {
      Navigator.pop(context, _matches[index]);
    }
  }

  Widget _search(BuildContext context) {
    final s = context.l10n;
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        final keyboard = HardwareKeyboard.instance;
        if (!_field.hasPrimaryFocus ||
            keyboard.isControlPressed ||
            keyboard.isAltPressed ||
            keyboard.isMetaPressed ||
            keyboard.isShiftPressed ||
            (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        final enter =
            key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter;
        final down = key == LogicalKeyboardKey.arrowDown;
        if (!down &&
            key != LogicalKeyboardKey.arrowUp &&
            !enter &&
            key != LogicalKeyboardKey.escape) {
          return KeyEventResult.ignored;
        }
        if (_composing) return KeyEventResult.skipRemainingHandlers;
        if (key == LogicalKeyboardKey.escape) return KeyEventResult.ignored;
        if (enter) {
          if (event is KeyDownEvent) _choose(_active);
        } else if (_matches.isNotEmpty) {
          final next = (_active + (down ? 1 : -1))
              .clamp(0, _matches.length - 1)
              .toInt();
          if (_active != next) setState(() => _active = next);
          _showActive();
        }
        return KeyEventResult.handled;
      },
      child: TextField(
        controller: _input,
        focusNode: _field,
        autofocus: true,
        autofillHints: null,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.search,
        onEditingComplete: () => _choose(_active),
        decoration: InputDecoration(
          isDense: true,
          labelText: s.searchSettings,
          prefixIcon: _query.isEmpty
              ? const Icon(Icons.search_rounded)
              : IconButton(
                  tooltip: s.clearSearch,
                  icon: const Icon(Icons.backspace_outlined),
                  onPressed: () {
                    _input.clear();
                    _field.requestFocus();
                  },
                ),
          suffixIcon: const CloseButton(),
        ),
      ),
    );
  }

  Widget _result(BuildContext context, int index) {
    final (hit, label) = _matches[index];
    final selected = index == _active;
    final colors = Theme.of(context).colorScheme;
    return Focus(
      focusNode: _results._nodes[index],
      includeSemantics: false,
      onFocusChange: (focused) {
        if (focused && mounted && index < _matches.length && index != _active) {
          _reveal++;
          setState(() => _active = index);
        }
      },
      child: Semantics(
        liveRegion: selected,
        value: selected
            ? context.l10n.readingFlowMatch(index + 1, _matches.length)
            : null,
        child: ListTile(
          selected: selected,
          selectedTileColor: colors.secondaryContainer,
          selectedColor: colors.onSecondaryContainer,
          title: Text(label),
          subtitle: Text(widget.tabs[hit.tab]),
          onTap: () => _choose(index),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyF, control: true):
          _field.requestFocus,
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
          _field.requestFocus,
      const SingleActivator(
        LogicalKeyboardKey.escape,
        includeRepeats: false,
      ): () {
        if (ModalRoute.isCurrentOf(context) == true) {
          Navigator.maybePop(context);
        }
      },
    },
    child: Dialog(
      insetPadding: const EdgeInsets.all(Space.md),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 540),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(Space.sm),
              child: _search(context),
            ),
            Expanded(
              child: _matches.isEmpty
                  ? Center(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(context.l10n.noMatchesFound),
                      ),
                    )
                  : NotificationListener<ScrollMetricsNotification>(
                      onNotification: (event) {
                        // Lazy rows refine the extent as we scroll. Only a
                        // viewport resize should bring the selection back.
                        if (event.depth == 0 &&
                            _viewport != event.metrics.viewportDimension) {
                          _viewport = event.metrics.viewportDimension;
                          if (_field.hasFocus) _showActive();
                        }
                        return false;
                      },
                      child: ListView.builder(
                        controller: _results.scroll,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        itemCount: _matches.length,
                        itemBuilder: _result,
                      ),
                    ),
            ),
          ],
        ),
      ),
    ),
  );
}
