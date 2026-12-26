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
  List<Widget>? rows;

  List<Widget> attach(List<Widget> items) {
    rows = items;
    while (_nodes.length < items.length) {
      _nodes.add(FocusNode(skipTraversal: true));
    }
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
  Future<void> reveal(int index, String? detail, bool Function() current) async {
    final items = rows!;
    for (var pass = 0; pass <= items.length && current(); pass++) {
      if (scroll.positions.length != 1 || items.length != rows?.length) return;
      final position = scroll.position;
      if (!position.hasContentDimensions || position.isScrollingNotifier.value) return;
      final row = _nodes[index];
      final target = row.context;
      if (target != null && target.mounted && row.parent != null) {
        // A grouped control (for example typography) can fill several screens.
        // Look only inside this mounted group for its visible subheading.
        BuildContext? heading;
        void locate(Element element) {
          if (heading != null) return;
          final child = element.widget;
          if (child is Text && child.data == detail) {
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
      var distance = items.length;
      double? offset;
      for (var i = 0; i < items.length; i++) {
        final node = _nodes[i];
        if ((i - index).abs() >= distance || node.parent == null) continue;
        final context = node.context;
        if (context == null || !context.mounted) continue;
        final box = context.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final viewport = RenderAbstractViewport.of(box);
        final top = viewport.getOffsetToReveal(box, 0).offset;
        offset = i < index ? top + box.size.height : top - position.viewportDimension;
        distance = (i - index).abs();
      }
      if (offset == null) return;
      final next = offset.clamp(position.minScrollExtent, position.maxScrollExtent);
      if ((position.pixels - next).abs() < .5) return;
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
    if (item is ReaderTypeControls) {
      return [
        s.fontSize, s.font, s.lineHeight, s.fontWeight, s.paragraphSpacing,
        s.paragraphIndent, s.optionsLetterSpacing, s.optionsReadingSpeed,
      ];
    }
    final title = switch (item) {
      SwitchListTile(:final title) || ListTile(:final title) => title,
      Text() => item,
      _ => null,
    };
    if (title is Text && title.data != null) {
      final label = title.data!;
      if (label == s.readerPresetFontKept) return const [];
      return [
        label,
        if (label == s.translationSettingsTitle) ...[
          s.readerTranslationOrigin, s.readerTranslationTarget,
        ],
      ];
    }
    final navigation = ReaderNavigationControls.searchLabels(context, item);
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
    hits.add((tab: 3, labels: [
      s.readerFonts, s.readerFontHint,
      if (owner.fonts?.catalog != null) ...[s.fontBuiltIn, s.fontGoogle, s.fontMine],
    ]));
    _finding = true;
    try {
      final result = await showDialog<(_SettingHit, String)>(
        context: context,
        animationStyle: _reduced || MediaQuery.disableAnimationsOf(context)
            ? AnimationStyle.noAnimation
            : null,
        builder: (_) => _SettingFinder(hits: hits, tabs: names),
      );
      bool current() => context.mounted && host?.isCurrent == true &&
          identical(widget.settings, owner) && DefaultTabController.of(context) == tabs;
      if (!current()) return;
      if (result == null) {
        if (previous?.context?.mounted == true) previous!.requestFocus();
        return;
      }
      final (hit, label) = result;
      FocusManager.instance.primaryFocus?.unfocus();
      tabs.animateTo(hit.tab);
      if (hit.tab == 3) return;
      final list = _lists[hit.tab];
      do {
        await WidgetsBinding.instance.endOfFrame;
        if (!current() || tabs.index != hit.tab) return;
      } while (tabs.indexIsChanging && !list.scroll.hasClients);
      final rows = list.rows;
      if (rows == null) return;
      final index = rows.indexWhere((item) =>
          _labels(context, item).firstOrNull == hit.labels.first);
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
  String _term = '';

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final matches = <(_SettingHit, String)>[];
    for (final hit in widget.hits) {
      final label = hit.labels.where((v) => v.toLowerCase().contains(_term)).firstOrNull;
      if (label != null || widget.tabs[hit.tab].toLowerCase().contains(_term)) {
        matches.add((hit, label ?? hit.labels.first));
      }
    }
    void choose((_SettingHit, String) hit) {
      if (ModalRoute.isCurrentOf(context) == true) Navigator.pop(context, hit);
    }
    return Dialog(
      insetPadding: const EdgeInsets.all(Space.md),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520, maxHeight: 540),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(Space.sm),
              child: TextField(
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  labelText: s.searchSettings,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: const CloseButton(),
                ),
                onChanged: (value) => setState(() => _term = value.trim().toLowerCase()),
                onSubmitted: (_) {
                  if (matches.isNotEmpty) choose(matches.first);
                },
              ),
            ),
            Expanded(
              child: matches.isEmpty
                  ? Center(child: Text(s.noMatchesFound))
                  : ListView.builder(
                      key: ValueKey(_term),
                      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: matches.length,
                      itemBuilder: (_, i) {
                        final (hit, label) = matches[i];
                        return ListTile(
                          title: Text(label),
                          subtitle: Text(widget.tabs[hit.tab]),
                          onTap: () => choose(matches[i]),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
