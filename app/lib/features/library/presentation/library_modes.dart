import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart';
import '../../../design/reader_tabs.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../preferences/presentation/library_display.dart';

extension LibraryModeLabel on LibraryMode {
  String title(AppStrings s) => switch (this) {
    LibraryMode.universal => s.libraryModesUniversal,
    LibraryMode.novels => s.libraryModesNovels,
    LibraryMode.manga => s.libraryModesManga,
    LibraryMode.movies => s.libraryModesMovies,
    LibraryMode.series => s.libraryModesSeries,
    LibraryMode.audio => s.libraryModesAudio,
  };

  IconData get icon => switch (this) {
    LibraryMode.universal => Icons.dashboard_outlined,
    LibraryMode.novels => Icons.menu_book_rounded,
    LibraryMode.manga => Icons.collections_outlined,
    LibraryMode.movies => Icons.movie_outlined,
    LibraryMode.series => Icons.live_tv_rounded,
    LibraryMode.audio => Icons.headphones_rounded,
  };

  bool get mediaOnly =>
      this != LibraryMode.universal && this != LibraryMode.novels;
}

class LibraryModeTabs extends StatefulWidget {
  const LibraryModeTabs({
    super.key,
    required this.modes,
    required this.selected,
    required this.onChoose,
  });

  final List<LibraryMode> modes;
  final LibraryMode selected;
  final ValueChanged<LibraryMode>? onChoose;

  @override
  State<LibraryModeTabs> createState() => _LibraryModeTabsState();
}

class _LibraryModeTabsState extends State<LibraryModeTabs>
    with TickerProviderStateMixin {
  TabController? _controller;
  bool _animate = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync(activeMotion(context));
  }

  @override
  void didUpdateWidget(LibraryModeTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync(_animate);
  }

  // Tapping a tab already starts the indicator animation. Keep its controller
  // and scroll offset, and only reset the index for an external selection.
  void _sync(bool animate) {
    final controller = _controller;
    final index = widget.modes.indexOf(widget.selected);
    if (controller == null ||
        controller.length != widget.modes.length ||
        _animate != animate) {
      _animate = animate;
      controller?.dispose();
      _controller = TabController(
        length: widget.modes.length,
        initialIndex: index,
        animationDuration: animate ? null : Duration.zero,
        vsync: this,
      );
    } else if (controller.index != index) {
      controller.index = index;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final modes = widget.modes;
    final onChoose = widget.onChoose;
    return ExcludeFocus(
      excluding: onChoose == null,
      child: IgnorePointer(
        ignoring: onChoose == null,
        child: ReaderTabs(
          controller: _controller,
          onTap: (i) => onChoose?.call(modes[i]),
          tabs: [
            for (final mode in modes)
              Tab(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(mode.icon, size: 18),
                    const SizedBox(width: Space.sm),
                    Text(mode.title(s)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The draft is isolated from the live shelf, including changes made while
/// moving between the individual layout editors. Only Apply writes it.
class LibraryModesSheet extends StatefulWidget {
  const LibraryModesSheet({
    super.key,
    required this.settings,
    required this.selected,
  });
  final ReadingPreferences settings;
  final LibraryMode selected;

  @override
  State<LibraryModesSheet> createState() => _LibraryModesSheetState();
}

class _LibraryModesSheetState extends State<LibraryModesSheet> {
  late final _original = widget.settings.libraryModes;
  late LibraryModes _draft = _original;
  late LibraryMode _editing = _draft.visible.contains(widget.selected)
      ? widget.selected
      : _draft.initial;
  bool _saving = false;

  void _toggle(LibraryMode mode, bool visible) {
    final tabs = {..._draft.visible};
    if (visible) {
      tabs.add(mode);
    } else {
      tabs.remove(mode);
    }
    if (tabs.isEmpty) return;
    setState(() {
      final initial = tabs.contains(_draft.initial)
          ? _draft.initial
          : LibraryMode.values.firstWhere(tabs.contains);
      _draft = _draft.copyWith(initial: initial, visible: tabs);
      if (!tabs.contains(_editing)) _editing = initial;
    });
  }

  void _style(LibraryStyle value) => setState(() {
    _draft = _draft.copyWith(styles: {_editing: value});
  });

  Future<void> _apply() async {
    if (_saving || ModalRoute.isCurrentOf(context) != true) return;
    if (!identical(widget.settings.libraryModes, _original)) {
      notify(context, context.l10n.bookFlowShelfChanged);
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.settings.saveLibraryModes(_draft);
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        Navigator.pop(context, _draft);
      }
    } catch (_) {
      if (mounted) notify(context, context.l10n.shelfSaveFailed);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final style = _draft.style(_editing);
    final settings = widget.settings;
    final modes = LibraryMode.values.where(_draft.visible.contains);
    String shape(LibraryAspect value) => switch (value) {
      LibraryAspect.automatic => s.libraryModesAuto,
      LibraryAspect.portrait => s.libraryModesPortrait,
      LibraryAspect.square => s.libraryModesSquare,
      LibraryAspect.wide => s.libraryModesWide,
    };
    Widget choices(List<Widget> children) => Padding(
      padding: Space.gutter,
      child: Wrap(spacing: Space.sm, runSpacing: Space.xs, children: children),
    );
    Widget chooseMode(LibraryMode selected, ValueChanged<LibraryMode> choose) =>
        choices([
          for (final mode in modes)
            ChoiceChip(
              label: Text(mode.title(s)),
              selected: selected == mode,
              onSelected: (on) {
                if (on) setState(() => choose(mode));
              },
            ),
        ]);
    Widget toggle(String label, bool value, ValueChanged<bool> change) =>
        SwitchListTile.adaptive(
          title: Text(label),
          value: value,
          onChanged: change,
        );
    final actions = Padding(
      padding: Space.gutter,
      child: OverflowBar(
        alignment: MainAxisAlignment.end,
        spacing: Space.sm,
        children: [
          TextButton(
            onPressed: () => setState(() {
              _draft = LibraryModes();
              _editing = _draft.initial;
            }),
            child: Text(s.reset),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.cancel),
          ),
          FilledButton(onPressed: _apply, child: Text(s.apply)),
        ],
      ),
    );
    return PopScope(
      canPop: !_saving,
      child: IgnorePointer(
        ignoring: _saving,
        child: ExcludeFocus(
          excluding: _saving,
          child: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, box) {
                final scrollActions =
                    box.maxHeight < 360 ||
                    MediaQuery.textScalerOf(context).scale(14) > 22;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_saving) const LoadingBar(),
                    Flexible(
                      child: ListView(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: Space.sm),
                        children: [
                          Padding(
                            padding: Space.gutter,
                            child: Text(
                              s.libraryModes,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          SwitchListTile.adaptive(
                            title: Text(s.libraryModesEnable),
                            subtitle: Text(s.libraryModesHint),
                            value: _draft.enabled,
                            onChanged: (value) => setState(() {
                              _draft = _draft.copyWith(enabled: value);
                            }),
                          ),
                          if (_draft.enabled) ...[
                            SectionHeader(s.libraryModesVisible),
                            choices([
                              for (final mode in LibraryMode.values)
                                FilterChip(
                                  label: Text(mode.title(s)),
                                  selected: _draft.visible.contains(mode),
                                  onSelected:
                                      _draft.visible.length == 1 &&
                                          _draft.visible.contains(mode)
                                      ? null
                                      : (on) => _toggle(mode, on),
                                ),
                            ]),
                            if (_draft.visible.length > 1) ...[
                              SectionHeader(s.libraryModesDefault),
                              chooseMode(_draft.initial, (mode) {
                                _draft = _draft.copyWith(initial: mode);
                              }),
                            ],
                            const Divider(),
                            SectionHeader(s.libraryModesCustomize),
                            chooseMode(_editing, (mode) => _editing = mode),
                            toggle(
                              s.libraryModesFollow,
                              style.layout == null,
                              (inherit) => _style(
                                style.copyWith(
                                  inherit: inherit,
                                  layout: settings.layout,
                                  columns: settings.columns,
                                  landscapeColumns: settings.landscapeColumns,
                                ),
                              ),
                            ),
                            if (style.layout != null)
                              LibraryDisplayControls(
                                key: ValueKey(_editing),
                                layout: style.layout!,
                                columns: style.columns,
                                landscapeColumns: style.landscapeColumns,
                                onLayoutChanged: (value) =>
                                    _style(style.copyWith(layout: value)),
                                onColumnsChanged: (value) =>
                                    _style(style.copyWith(columns: value)),
                                onLandscapeColumnsChanged: (value) => _style(
                                  style.copyWith(landscapeColumns: value),
                                ),
                              ),
                            SectionHeader(s.libraryModesAspect),
                            choices([
                              for (final aspect in LibraryAspect.values)
                                ChoiceChip(
                                  label: Text(shape(aspect)),
                                  selected: style.aspect == aspect,
                                  onSelected: (on) {
                                    if (on) {
                                      _style(style.copyWith(aspect: aspect));
                                    }
                                  },
                                ),
                            ]),
                            toggle(
                              s.libraryModesMetadata,
                              style.metadata,
                              (v) => _style(style.copyWith(metadata: v)),
                            ),
                            toggle(
                              s.libraryModesSource,
                              style.source,
                              (v) => _style(style.copyWith(source: v)),
                            ),
                            toggle(
                              s.libraryModesProgress,
                              style.progress,
                              (v) => _style(style.copyWith(progress: v)),
                            ),
                            toggle(
                              s.showResumeCard,
                              style.resume,
                              (v) => _style(style.copyWith(resume: v)),
                            ),
                          ],
                          if (scrollActions) actions,
                        ],
                      ),
                    ),
                    if (!scrollActions) actions,
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
