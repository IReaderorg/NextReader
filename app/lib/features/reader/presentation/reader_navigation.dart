import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kPrecisePointerHitSlop;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyRepeatEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart'
    show ActionTile, MetadataLabel, SettingsGroup;
import 'package:omnira/design/motion.dart' show LoadingBar, LoadingSpinner;
import 'package:omnira/design/navigation.dart' show HomeToolbar, SectionHeader;
import 'package:omnira/design/theme.dart';
import 'package:omnira/design/reading_bottom_bar.dart';
import 'package:omnira/l10n/app_strings.dart';
import 'package:omnira/shared/domain/numbers.dart' show positiveInteger;

import '../domain/reader_options.dart';
import 'auto_scroll.dart';
import 'notebook/notebook.dart' show ChapterFind;

/// Observe brief taps without taking the long-press or pan recognizer away
/// from selectable text. A second pointer, movement or long hold cancels it.
class ReaderTouchSurface extends StatefulWidget {
  const ReaderTouchSurface({
    super.key,
    required this.options,
    required this.onAction,
    required this.child,
  });

  /// Button taps finish before the surrounding page sees pointer-up.
  /// Do not also turn a page or hide the reader's controls.
  static Widget action({required Widget child}) => Builder(
    builder: (context) => Listener(
      onPointerUp: (_) =>
          context.findAncestorStateOfType<_ReaderTouchSurfaceState>()?._clear(),
      child: child,
    ),
  );

  final ReaderOptions options;
  final ValueChanged<ReadingAction> onAction;
  final Widget child;

  @override
  State<ReaderTouchSurface> createState() => _ReaderTouchSurfaceState();
}

class _ReaderTouchSurfaceState extends State<ReaderTouchSurface> {
  final _contacts = <int>{};
  PointerDownEvent? _start;
  Timer? _timeout;

  // SelectableText owns its recognizers, but a raw pointer listener also
  // sees the tap that collapses a selection or extends it with Shift.
  bool get _selecting {
    if (!widget.options.selectable) return false;
    if (HardwareKeyboard.instance.isShiftPressed) return true;
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus == null || !focus.mounted) return false;
    final editor = focus.findAncestorStateOfType<EditableTextState>();
    if (editor == null || !editor.widget.readOnly) return false;
    final range = editor.textEditingValue.selection;
    return range.isValid &&
        !range.isCollapsed &&
        identical(
          focus.findAncestorStateOfType<_ReaderTouchSurfaceState>(),
          this,
        );
  }

  bool _systemEdge(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.touch) return false;
    final edges = MediaQuery.systemGestureInsetsOf(context);
    if (edges == EdgeInsets.zero) return false;
    // Insets belong to the window, not the centered chapter or RTL text.
    final size = MediaQuery.sizeOf(context);
    final at = event.position;
    return at.dx < edges.left ||
        at.dx >= size.width - edges.right ||
        at.dy < edges.top ||
        at.dy >= size.height - edges.bottom;
  }

  bool _moved(PointerDownEvent down, Offset at) {
    final slop = down.kind == PointerDeviceKind.mouse
        ? kPrecisePointerHitSlop
        : 12.0;
    return (at - down.position).distanceSquared > slop * slop;
  }

  void _clear() {
    _start = null;
    _timeout?.cancel();
    _timeout = null;
  }

  @override
  void didUpdateWidget(ReaderTouchSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.options;
    final next = widget.options;
    if (old.mode != next.mode ||
        old.selectable != next.selectable ||
        old.tapZones != next.tapZones ||
        old.invertTaps != next.invertTaps) {
      _clear();
    }
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) {
      _contacts.add(event.pointer);
      if (_contacts.length != 1 ||
          event.buttons != 1 ||
          _systemEdge(event) ||
          _selecting) {
        _clear();
        return;
      }
      _start = event;
      _timeout = Timer(const Duration(milliseconds: 330), _clear);
    },
    onPointerMove: (event) {
      final down = _start;
      if (down != null &&
          (event.buttons != 1 || _moved(down, event.position))) {
        _clear();
      }
    },
    onPointerSignal: (_) => _clear(),
    onPointerCancel: (event) {
      _contacts.remove(event.pointer);
      _clear();
    },
    onPointerUp: (event) {
      _contacts.remove(event.pointer);
      final down = _start;
      _clear();
      if (down == null ||
          down.pointer != event.pointer ||
          _moved(down, event.position) ||
          ModalRoute.isCurrentOf(context) == false ||
          _selecting) {
        return;
      }
      final width = context.size?.width ?? 0;
      if (width > 0) {
        widget.onAction(widget.options.tap(down.localPosition.dx / width));
      }
    },
    child: widget.child,
  );
}

enum ReaderEdition { original, translated, interleaved, sideBySide }

class ReaderTopBar extends StatelessWidget {
  const ReaderTopBar({
    super.key,
    required this.title,
    required this.bookmarked,
    required this.onBookmark,
    this.bookmarkBusy = false,
    required this.onActions,
    this.onFind,
    this.siteAction,
    this.chapterAction,
    this.counter,
    this.edition,
    this.onEdition,
    this.onEditionOpened,
    this.allowColumns = true,
  });

  final String title;
  final Widget? counter;
  final bool bookmarked;
  final bool bookmarkBusy;
  final VoidCallback? onBookmark, onActions, onFind;
  final Widget? siteAction;
  // A catalog chapter has no saved identity for bookmarks or the notebook.
  final Widget? chapterAction;
  final ReaderEdition? edition;
  final ValueChanged<ReaderEdition>? onEdition;
  final VoidCallback? onEditionOpened;
  final bool allowColumns;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = colors.surface == colors.surfaceContainerHighest;
    final selected = edition;
    final choose = onEdition;
    String label(ReaderEdition value) => switch (value) {
      ReaderEdition.original => s.readingFlowOriginal,
      ReaderEdition.translated => s.translated,
      ReaderEdition.interleaved => s.optionsBilingualInterleaved,
      ReaderEdition.sideBySide => s.optionsBilingualSideBySide,
    };
    final bar = theme.appBarTheme;
    final customBar =
        bar.backgroundColor != null && bar.backgroundColor != colors.surface;
    final surface = customBar
        ? bar.backgroundColor!
        : colors.surfaceContainerLow;
    final foreground = bar.foregroundColor ?? colors.onSurface;
    final subtitle =
        counter ??
        (selected != null && choose != null
            ? Text(
                label(selected),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelMedium?.copyWith(color: foreground),
              )
            : null);
    final viewport = MediaQuery.sizeOf(context);
    final titleStyle =
        (subtitle == null && viewport.width >= Space.tablet
                ? bar.titleTextStyle ?? theme.textTheme.titleLarge
                : theme.textTheme.titleMedium)
            ?.copyWith(fontWeight: FontWeight.w600);
    final minimum = viewport.height < 460
        ? kToolbarHeight
        : bar.toolbarHeight ?? kToolbarHeight;
    final height =
        (MediaQuery.textScalerOf(context).scale(titleStyle?.fontSize ?? 16) *
                    (subtitle == null ? 1.5 : 3) +
                Space.sm)
            .clamp(minimum, 104.0)
            .toDouble();
    final heading = MetadataLabel(
      title,
      style: titleStyle?.copyWith(color: foreground),
    );
    final caption = subtitle == null
        ? heading
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              heading,
              // A long page counter can otherwise wrap below the AppBar's
              // hit area when the edition selector shares the title slot.
              DefaultTextStyle.merge(
                style: theme.textTheme.labelMedium?.copyWith(
                  color: bar.foregroundColor ?? colors.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: subtitle,
              ),
            ],
          );
    return SizedBox(
      height: height + MediaQuery.paddingOf(context).top,
      child: AppBar(
        toolbarHeight: height,
        backgroundColor: surface,
        foregroundColor: foreground,
        elevation: ink ? 0 : 4,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        shadowColor: colors.shadow.withValues(alpha: .4),
        shape: readingTopBarShape(context),
        leading: const BackButton(),
        leadingWidth: siteAction == null ? null : Space.target,
        titleSpacing: Space.xs,
        title: selected == null || choose == null
            ? caption
            : PopupMenuButton<ReaderEdition>(
                tooltip: s.readingFlowChooseEdition,
                initialValue: selected,
                onOpened: onEditionOpened,
                onSelected: (value) {
                  if (value != selected) choose(value);
                },
                itemBuilder: (_) => [
                  for (final value in ReaderEdition.values)
                    if (allowColumns || value != ReaderEdition.sideBySide)
                      CheckedPopupMenuItem(
                        value: value,
                        checked: value == selected,
                        child: Text(label(value)),
                      ),
                ],
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: Space.target),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(child: caption),
                      const SizedBox(width: Space.xs),
                      Icon(
                        Icons.arrow_drop_down_rounded,
                        semanticLabel: counter == null ? null : label(selected),
                      ),
                    ],
                  ),
                ),
              ),
        actions: [
          if (siteAction case final site?)
            SizedBox.square(dimension: Space.target, child: site),
          if (onFind != null)
            IconButton(
              onPressed: onFind,
              tooltip: s.readerSearchChapter,
              icon: const Icon(Icons.search_rounded),
            ),
          if (chapterAction case final action?)
            action
          else ...[
            IconButton(
              onPressed: bookmarkBusy ? null : onBookmark,
              tooltip: bookmarkBusy
                  ? s.loading
                  : bookmarked
                  ? s.readerRemoveBookmark
                  : s.readerBookmarkChapter,
              isSelected: bookmarked,
              selectedIcon: bookmarkBusy
                  ? null
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        color: customBar
                            ? foreground.withValues(alpha: .16)
                            : colors.secondaryContainer,
                        shape: BoxShape.circle,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: Icon(
                          Icons.bookmark_rounded,
                          size: 20,
                          color: customBar
                              ? foreground
                              : colors.onSecondaryContainer,
                        ),
                      ),
                    ),
              icon: bookmarkBusy
                  ? Semantics(
                      liveRegion: true,
                      child: const SizedBox.square(
                        dimension: 24,
                        child: LoadingSpinner(),
                      ),
                    )
                  : const Icon(Icons.bookmark_border_rounded),
            ),
            IconButton(
              onPressed: onActions,
              tooltip: s.readerActions,
              icon: const Icon(Icons.more_vert_rounded),
            ),
          ],
          const SizedBox(width: Space.xs),
        ],
      ),
    );
  }
}

/// The reader reserves space for the field above the active passage.
class ChapterFindBar extends StatefulWidget {
  const ChapterFindBar({
    super.key,
    required this.search,
    required this.field,
    required this.onClose,
    this.hint,
  });

  final ChapterFind search;
  final FocusNode field;
  final VoidCallback onClose;
  final String? hint;

  @override
  State<ChapterFindBar> createState() => _ChapterFindBarState();
}

class _ChapterFindBarState extends State<ChapterFindBar> {
  final _input = TextEditingController();
  final _number = TextEditingController();
  final _numberFocus = FocusNode();
  ChapterFind? _jump;
  bool _invalid = false;
  String _committed = '';

  @override
  void initState() {
    super.initState();
    _seedQuery();
    _input.addListener(_changed);
  }

  @override
  void didUpdateWidget(ChapterFindBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.search, oldWidget.search)) {
      _detachJump();
      _seedQuery();
    }
  }

  void _seedQuery() {
    _committed = widget.search.query;
    _input.value = TextEditingValue(
      text: _committed,
      selection: TextSelection.collapsed(offset: _committed.length),
    );
  }

  @override
  void dispose() {
    _detachJump();
    _numberFocus.dispose();
    _number.dispose();
    _input.dispose();
    super.dispose();
  }

  bool get _composing => !_input.value.composing.isCollapsed;

  void _changed() {
    // Composition can finish without a text change, so observe the editing
    // value but ignore cursor movement and unfinished conversion candidates.
    if (_jump != null && (_composing || _input.text != _committed)) {
      _invalidateJump();
    }
    if (_composing || _input.text == _committed) return;
    _committed = _input.text;
    widget.search.change(_committed);
  }

  // Keep the search route current. Pushing a number dialog would end Find
  // and invalidate the saved-translation lookup.
  void _startJump() {
    final search = widget.search;
    if (_jump != null ||
        _composing ||
        !search.canJump ||
        _input.text.trim() != search.query ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final value = search.number.toString();
    _number.value = TextEditingValue(
      text: value,
      selection: TextSelection(baseOffset: 0, extentOffset: value.length),
    );
    setState(() {
      _invalid = false;
      _jump = search..addListener(_invalidateJump);
    });
    _numberFocus.requestFocus();
  }

  void _detachJump() {
    _jump?.removeListener(_invalidateJump);
    _jump = null;
  }

  void _invalidateJump() {
    if (_jump != null) setState(_detachJump);
  }

  void _cancelJump() {
    _invalidateJump();
    if (ModalRoute.isCurrentOf(context) == true) widget.field.requestFocus();
  }

  void _submitJump() {
    final search = _jump;
    if (search == null || !_number.value.composing.isCollapsed) return;
    if (!search.canJump ||
        _composing ||
        _input.text.trim() != search.query ||
        ModalRoute.isCurrentOf(context) != true ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _invalidateJump();
      return;
    }
    final target = positiveInteger(_number.text);
    if (target == null || target > search.total) {
      setState(() => _invalid = true);
      _numberFocus.requestFocus();
      _number.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _number.text.length,
      );
      return;
    }
    _cancelJump();
    search.jumpTo(target);
  }

  Widget _jumpField(AppStrings s) => TextField(
    key: const Key('reader-match-number'),
    controller: _number,
    focusNode: _numberFocus,
    autofillHints: null,
    keyboardType: TextInputType.number,
    textInputAction: TextInputAction.done,
    textDirection: TextDirection.ltr,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    onEditingComplete: _submitJump,
    onChanged: (_) {
      if (_invalid) setState(() => _invalid = false);
    },
    decoration: InputDecoration(
      isDense: true,
      labelText: s.readingFlowMatchNumber,
      hintText: s.readingFlowMatch(widget.search.number, widget.search.total),
      errorText: _invalid ? s.readingFlowMatchRange(widget.search.total) : null,
      errorMaxLines: 5,
    ),
  );

  void _step(bool forward) {
    final search = widget.search;
    if (_composing) return;
    search.step(forward);
  }

  Widget _field(AppStrings s) => Focus(
    canRequestFocus: false,
    onKeyEvent: (_, event) {
      final keyboard = HardwareKeyboard.instance;
      if (_composing ||
          !keyboard.isShiftPressed ||
          keyboard.isControlPressed ||
          keyboard.isAltPressed ||
          keyboard.isMetaPressed ||
          (event.logicalKey != LogicalKeyboardKey.enter &&
              event.logicalKey != LogicalKeyboardKey.numpadEnter)) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) _step(false);
      return event is KeyDownEvent || event is KeyRepeatEvent
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    },
    child: TextField(
      controller: _input,
      focusNode: widget.field,
      autofocus: true,
      autofillHints: null,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      textInputAction: TextInputAction.search,
      onEditingComplete: () {},
      onSubmitted: (_) => _step(true),
      decoration: InputDecoration(
        labelText: widget.hint ?? s.readerSearchChapter,
        isDense: true,
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: _input,
          builder: (_, value, _) => value.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  tooltip: s.clearSearch,
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () {
                    _input.clear();
                    widget.field.requestFocus();
                  },
                ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final ink = colors.surface == colors.surfaceContainerHighest;
    final search = widget.search;
    return Material(
      color: colors.surfaceContainerLow,
      shape: readingTopBarShape(context, radius: 20),
      clipBehavior: Clip.antiAlias,
      elevation: ink ? 0 : 3,
      shadowColor: colors.shadow.withValues(alpha: .35),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            Space.sm,
            Space.xs,
            Space.sm,
            Space.sm,
          ),
          child: ListenableBuilder(
            listenable: search,
            child: _field(s),
            builder: (context, field) {
              final error = search.error(s);
              final status =
                  error ??
                  (search.empty
                      ? s.noMatchesFound
                      : search.more && search.total == 0
                      ? (search.loading ? s.loading : s.readingFlowContinueFind)
                      : search.more
                      ? s.readingFlowMoreMatches(search.number, search.total)
                      : search.total > 0
                      ? s.readingFlowMatch(search.number, search.total)
                      : search.loading
                      ? s.loading
                      : '');
              final canStep =
                  !search.loading &&
                  error == null &&
                  (search.total > 1 || search.more);
              final actions = Row(
                mainAxisSize: MainAxisSize.min,
                children: _jump != null
                    ? [
                        IconButton(
                          tooltip: s.cancel,
                          onPressed: _cancelJump,
                          icon: const Icon(Icons.cancel_outlined),
                        ),
                        IconButton.filled(
                          tooltip: s.readingFlowGoToMatch,
                          onPressed: _submitJump,
                          icon: const Icon(Icons.check_rounded),
                        ),
                      ]
                    : [
                        IconButton(
                          tooltip: s.readingFlowPreviousMatch,
                          onPressed:
                              canStep && (!search.more || search.number > 1)
                              ? () => _step(false)
                              : null,
                          icon: const Icon(Icons.keyboard_arrow_up_rounded),
                        ),
                        IconButton(
                          tooltip: s.readingFlowNextMatch,
                          onPressed: canStep ? () => _step(true) : null,
                          icon: const Icon(Icons.keyboard_arrow_down_rounded),
                        ),
                      ],
              );
              final message = _jump != null
                  ? _jumpField(s)
                  : Semantics(
                      liveRegion: true,
                      child: search.canJump
                          ? Tooltip(
                              message: s.readingFlowGoToMatch,
                              child: TextButton(
                                onPressed: _startJump,
                                child: Text(status),
                              ),
                            )
                          : Text(
                              status,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: error == null
                                    ? theme.colorScheme.onSurfaceVariant
                                    : theme.colorScheme.error,
                              ),
                            ),
                    );
              return CallbackShortcuts(
                bindings: {
                  if (_jump != null)
                    const SingleActivator(LogicalKeyboardKey.escape):
                        _cancelJump,
                },
                child: LayoutBuilder(
                  builder: (context, box) {
                    final unit = MediaQuery.textScalerOf(context).scale(14);
                    final compact = box.maxWidth < Space.target * 3 + unit * 24;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            CloseButton(onPressed: widget.onClose),
                            Expanded(child: field!),
                            if (!compact &&
                                error == null &&
                                status.isNotEmpty) ...[
                              const SizedBox(width: Space.sm),
                              Flexible(child: message),
                            ],
                            if (!compact) actions,
                          ],
                        ),
                        if (compact || error != null)
                          Row(
                            children: [
                              Expanded(child: message),
                              if (error != null)
                                IconButton(
                                  tooltip: s.retry,
                                  onPressed: search.loading
                                      ? null
                                      : search.retry,
                                  icon: const Icon(Icons.refresh_rounded),
                                )
                              else
                                actions,
                            ],
                          ),
                        if (search.loading) const LoadingBar(),
                      ],
                    );
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A single, scrollable set of actions, populated only when the menu opens.
class ReaderActionSheet extends StatefulWidget {
  const ReaderActionSheet({super.key, required this.groups});

  final List<(String, List<(String, IconData, String)>)> groups;

  @override
  State<ReaderActionSheet> createState() => _ReaderActionSheetState();
}

class _ReaderActionSheetState extends State<ReaderActionSheet> {
  final _query = TextEditingController();
  final _field = FocusNode();
  final _scroll = ScrollController();
  bool _searching = false;
  bool _closing = false;

  @override
  void dispose() {
    _query.dispose();
    _field.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filter({required bool searching, bool clear = false}) {
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (clear) _query.clear();
    setState(() => _searching = searching);
    if (searching) _field.requestFocus();
  }

  void _select(String id) {
    if (_closing || ModalRoute.isCurrentOf(context) != true) return;
    _closing = true;
    Navigator.pop(context, id);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scale = MediaQuery.textScalerOf(context).scale(16);
    final s = context.l10n;
    final query = _query.text.trim().toLowerCase();
    final groups = widget.groups
        .map((group) {
          final (label, items) = group;
          if (query.isEmpty || label.toLowerCase().contains(query)) {
            return group;
          }
          return (
            label,
            items
                .where((item) => item.$3.toLowerCase().contains(query))
                .toList(),
          );
        })
        .where((group) => group.$2.isNotEmpty)
        .toList(growable: false);
    void search() => _filter(searching: true);
    void closeSearch() => _filter(searching: false, clear: true);
    final toolbar = HomeToolbar(
      s.readerActions,
      controller: _query,
      searchFocus: _field,
      hint: s.search,
      onSearch: (_) => _filter(searching: true),
      onClose: _searching ? closeSearch : null,
      onClear: _query.text.isEmpty
          ? null
          : () => _filter(searching: true, clear: true),
      actions: [
        IconButton(
          tooltip: s.search,
          icon: const Icon(Icons.search_rounded),
          onPressed: search,
        ),
        const CloseButton(),
      ],
    );
    Widget action((String, IconData, String) entry) {
      final (id, icon, label) = entry;
      return ActionTile(
        key: ValueKey('reader-action-$id'),
        icon: icon,
        title: label,
        showChevron: false,
        onTap: () => _select(id),
      );
    }

    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth >= 520 && scale <= 20 ? 2 : 1;
        // Keep the search field mounted as the keyboard changes sheet height.
        // On short screens the toolbar scrolls away with the results.
        final list = ListView(
          controller: _scroll,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          primary: false,
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.sm, Space.lg),
          children: [
            toolbar,
            if (groups.isEmpty)
              Padding(
                padding: const EdgeInsets.all(Space.lg),
                child: Semantics(
                  liveRegion: true,
                  child: Text(s.noResultsFound, textAlign: TextAlign.center),
                ),
              ),
            for (final (label, items) in groups) ...[
              SectionHeader(label, color: theme.colorScheme.primary),
              SettingsGroup(
                children: [
                  if (columns == 1)
                    for (final item in items) action(item)
                  else
                    for (var i = 0; i < items.length; i += 2)
                      Row(
                        children: [
                          Expanded(child: action(items[i])),
                          if (i + 1 < items.length)
                            Expanded(child: action(items[i + 1]))
                          else
                            const Spacer(),
                        ],
                      ),
                ],
              ),
            ],
          ],
        );
        return CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyF, control: true):
                search,
            const SingleActivator(LogicalKeyboardKey.keyF, meta: true): search,
            if (_searching)
              const SingleActivator(LogicalKeyboardKey.escape): closeSearch,
          },
          child: Focus(autofocus: true, skipTraversal: true, child: list),
        );
      },
    );
  }
}

class ReaderNavigationBar extends StatefulWidget {
  const ReaderNavigationBar({
    super.key,
    required this.index,
    required this.count,
    required this.progress,
    required this.seek,
    required this.previous,
    required this.next,
    required this.chapters,
    this.chapterTitle = '',
    this.jumpToChapter,
    this.titleAt,
    this.autoScroll,
    this.onListen,
    this.onSettings,
  });
  final int index, count;
  final String chapterTitle;
  final ValueChanged<int>? jumpToChapter;
  final String Function(int)? titleAt;
  final ValueListenable<double> progress;
  final ValueChanged<double>? seek;
  final VoidCallback? previous, next, onListen, onSettings;
  final VoidCallback chapters;
  final ReaderAutoScroll? autoScroll;

  @override
  State<ReaderNavigationBar> createState() => _ReaderNavigationBarState();
}

class _ReaderNavigationBarState extends State<ReaderNavigationBar> {
  final _drag = ValueNotifier<double?>(null);
  late final _headingIndex = ValueNotifier<int>(widget.index);
  late Listenable _positionChanges = Listenable.merge([widget.progress, _drag]);
  bool _withinChapter = false;
  bool _scrubbing = false;
  (Size, EdgeInsets, TextScaler, TextDirection)? _layout;

  void _cancelScrub() {
    _scrubbing = false;
    _drag.value = null;
    _headingIndex.value = widget.index;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final layout = (
      MediaQuery.sizeOf(context),
      MediaQuery.paddingOf(context),
      MediaQuery.textScalerOf(context),
      Directionality.of(context),
    );
    final covered = ModalRoute.isCurrentOf(context) == false;
    if (_scrubbing && (covered || _layout != layout)) _cancelScrub();
    _layout = layout;
  }

  @override
  void didUpdateWidget(ReaderNavigationBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      _positionChanges = Listenable.merge([widget.progress, _drag]);
    }
    if (oldWidget.index != widget.index ||
        oldWidget.count != widget.count ||
        oldWidget.progress != widget.progress ||
        oldWidget.autoScroll != widget.autoScroll ||
        widget.seek == null ||
        (oldWidget.jumpToChapter == null) != (widget.jumpToChapter == null)) {
      _cancelScrub();
    }
  }

  @override
  void dispose() {
    _scrubbing = false;
    _drag.dispose();
    _headingIndex.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final autoScroll = widget.autoScroll;
    final labels = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final short = MediaQuery.sizeOf(context).height < 460;
    final largeText = MediaQuery.textScalerOf(context).scale(12) > 16;
    final canSwitch =
        widget.jumpToChapter != null && widget.count > 1 && widget.seek != null;
    final chapters = canSwitch && !_withinChapter;
    final last = widget.count - 1;
    int preview(double value) => (value * last).round().clamp(0, last).toInt();
    Widget step(String label, IconData icon, VoidCallback? turn) =>
        SizedBox.square(
          dimension: Space.target,
          child: IconButton(
            onPressed: turn,
            icon: Icon(icon, size: 20),
            tooltip: label,
          ),
        );

    final showSteps =
        widget.count > 1 || widget.previous != null || widget.next != null;
    late final progressSlider = Row(
      children: [
        if (showSteps)
          step(
            labels.previousChapter,
            Icons.arrow_back_rounded,
            widget.previous,
          ),
        Expanded(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: showSteps ? 0 : Space.sm),
            child: SliderTheme(
              data: readingSliderTheme(context),
              child: Listener(
                onPointerCancel: (_) {
                  if (_scrubbing) _cancelScrub();
                },
                child: Semantics(
                  label: chapters ? labels.chapters : labels.progress,
                  child: ListenableBuilder(
                    listenable: chapters ? _drag : _positionChanges,
                    builder: (_, _) => Slider(
                      key: Key(
                        chapters ? 'reader-chapter-slider' : 'reader-progress',
                      ),
                      value:
                          (_drag.value ??
                                  (chapters
                                      ? widget.index / last
                                      : widget.progress.value))
                              .clamp(0.0, 1.0),
                      divisions: chapters && last <= 100 ? last : null,
                      onChangeStart: widget.seek == null
                          ? null
                          : (_) {
                              _scrubbing =
                                  mounted &&
                                  ModalRoute.isCurrentOf(context) != false;
                              if (_scrubbing) autoScroll?.stop();
                            },
                      semanticFormatterCallback: (candidate) => chapters
                          ? labels.chapterPosition(
                              preview(candidate) + 1,
                              widget.count,
                            )
                          : labels.readerProgressPercent(
                              (candidate * 100).round(),
                            ),
                      onChanged: widget.seek == null
                          ? null
                          : (n) {
                              if (!_scrubbing) return;
                              _drag.value = n;
                              if (chapters) _headingIndex.value = preview(n);
                            },
                      onChangeEnd: widget.seek == null
                          ? null
                          : (n) {
                              // Slider callbacks can outlive the chapter or the
                              // track geometry where this interaction started.
                              if (!_scrubbing) return;
                              _cancelScrub();
                              if (ModalRoute.isCurrentOf(context) == false) {
                                return;
                              }
                              if (!chapters) {
                                widget.seek?.call(n);
                                return;
                              }
                              final target = preview(n);
                              if (target != widget.index) {
                                widget.jumpToChapter?.call(target);
                              }
                            },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (showSteps)
          step(labels.nextChapter, Icons.arrow_forward_rounded, widget.next),
      ],
    );

    // Dragging within one chapter should only repaint the position control.
    final heading = ValueListenableBuilder<int>(
      valueListenable: _headingIndex,
      builder: (context, target, _) {
        final name = widget.titleAt?.call(target) ?? widget.chapterTitle;
        final pillBackground = chapters
            ? colors.secondaryContainer
            : colors.primaryContainer;
        final pillInk = canSwitch
            ? (chapters
                  ? colors.onSecondaryContainer
                  : colors.onPrimaryContainer)
            : colors.onSurfaceVariant;
        final positionStyle = theme.textTheme.labelMedium?.copyWith(
          color: pillInk,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        );
        final ratio = Text(
          labels.chapterRatio(target + 1, widget.count),
          semanticsLabel: labels.chapterPosition(target + 1, widget.count),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: positionStyle,
        );
        final position = chapters
            ? ratio
            : ListenableBuilder(
                listenable: _positionChanges,
                builder: (context, _) {
                  final value = _drag.value ?? widget.progress.value;
                  return Text(
                    labels.readerProgressPercent(
                      (value.clamp(0.0, 1.0) * 100).round(),
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: positionStyle,
                  );
                },
              );
        return Padding(
          padding: const EdgeInsetsDirectional.only(start: Space.xs),
          child: Row(
            children: [
              Expanded(
                child: MetadataLabel(
                  name.isNotEmpty
                      ? name
                      : labels.bookOrdinal(labels.formatNumber(target + 1)),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: colors.onSurface,
                  ),
                ),
              ),
              if (canSwitch) ...[
                const SizedBox(width: Space.sm),
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: Space.target,
                    maxWidth: 168,
                  ),
                  child: Tooltip(
                    message: chapters
                        ? labels.readerSeekText
                        : labels.readerSeekChapter,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        foregroundColor: pillInk,
                        visualDensity: VisualDensity.standard,
                        minimumSize: const Size(0, Space.target),
                        padding: EdgeInsets.zero,
                        shape: const RoundedRectangleBorder(
                          borderRadius: Space.pill,
                        ),
                      ),
                      onPressed: () {
                        autoScroll?.stop();
                        setState(() {
                          _cancelScrub();
                          _withinChapter = !_withinChapter;
                        });
                      },
                      child: ReadingPillBadge(
                        backgroundColor: pillBackground,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              chapters
                                  ? Icons.menu_book_rounded
                                  : Icons.subject_rounded,
                              size: 15,
                              color: pillInk,
                            ),
                            const SizedBox(width: 6),
                            Flexible(child: position),
                            if (!largeText) ...[
                              const SizedBox(width: Space.xs),
                              Icon(
                                Icons.swap_horiz_rounded,
                                size: 14,
                                color: pillInk.withValues(alpha: .72),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ] else if (widget.count > 1)
                Flexible(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Space.sm),
                    child: ratio,
                  ),
                ),
            ],
          ),
        );
      },
    );

    final scrubber = widget.seek == null
        ? null
        : DecoratedBox(
            decoration: readingTrayDecoration(context),
            child: autoScroll == null
                ? progressSlider
                : AutomaticScrollBar(
                    controller: autoScroll,
                    progress: progressSlider,
                  ),
          );

    final progress = Column(
      mainAxisSize: MainAxisSize.min,
      children: [heading, ?scrubber],
    );

    final count =
        1 +
        (widget.onListen == null ? 0 : 1) +
        (autoScroll == null ? 0 : 1) +
        (widget.onSettings == null ? 0 : 1);
    Widget actions(BuildContext context, BoxConstraints box) {
      final slot = box.maxWidth / count;
      final captions = slot >= 70 && !largeText && !short;
      final captionStyle =
          (slot >= 110
                  ? theme.textTheme.labelMedium
                  : theme.textTheme.labelSmall)
              ?.copyWith(fontWeight: FontWeight.w500);
      Widget action({
        Key? key,
        required IconData icon,
        required String label,
        required String tooltip,
        required VoidCallback? onTap,
        bool? active,
      }) => Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: TextButton(
          key: key,
          onPressed: onTap,
          style: TextButton.styleFrom(
            foregroundColor: active == true
                ? colors.onSecondaryContainer
                : colors.onSurface,
            backgroundColor: active == true ? colors.secondaryContainer : null,
            // Desktop density otherwise subtracts from the minimum itself.
            visualDensity: VisualDensity.standard,
            minimumSize: const Size.square(Space.target),
            padding: EdgeInsets.symmetric(
              vertical: captions ? 6 : Space.xs,
              horizontal: Space.xs,
            ),
            shape: const RoundedRectangleBorder(borderRadius: Space.control),
            textStyle: captionStyle,
          ),
          child: Semantics(
            label: active == null ? tooltip : labels.autoScroll,
            toggled: active,
            excludeSemantics: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22),
                if (captions) ...[
                  const SizedBox(height: Space.xs),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(label, semanticsLabel: tooltip, maxLines: 1),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
      return Row(
        children: [
          Expanded(
            child: action(
              key: const Key('reader-chapters'),
              icon: Icons.format_list_bulleted_rounded,
              label: labels.chapters,
              tooltip: labels.chapters,
              onTap: widget.chapters,
            ),
          ),
          if (widget.onListen != null)
            Expanded(
              child: action(
                icon: Icons.headphones_rounded,
                label: labels.play,
                tooltip: labels.bookListen,
                onTap: widget.onListen,
              ),
            ),
          if (autoScroll != null)
            Expanded(
              child: ListenableBuilder(
                listenable: autoScroll,
                builder: (context, _) => action(
                  key: autoScroll.running
                      ? const Key('reader-stop-scroll')
                      : null,
                  icon: autoScroll.running
                      ? Icons.pause_rounded
                      : Icons.speed_rounded,
                  label: autoScroll.running
                      ? labels.pause
                      : slot < 82
                      ? labels.auto
                      : labels.autoScroll,
                  tooltip: autoScroll.running
                      ? labels.pause
                      : labels.autoScroll,
                  active: autoScroll.running,
                  onTap: autoScroll.running
                      ? autoScroll.stop
                      : autoScroll.available
                      ? () => unawaited(
                          autoScroll.start(
                            MediaQuery.devicePixelRatioOf(context),
                          ),
                        )
                      : null,
                ),
              ),
            ),
          if (widget.onSettings != null)
            Expanded(
              child: action(
                icon: Icons.tune_rounded,
                label: labels.settings,
                tooltip: labels.bookPreferences,
                onTap: widget.onSettings,
              ),
            ),
        ],
      );
    }

    return ReadingBottomBar(
      child: LayoutBuilder(
        builder: (context, box) {
          final horizontal = box.maxWidth < 360 || short ? Space.sm : Space.md;
          final innerWidth = box.maxWidth - horizontal * 2;
          final dock = ReadingControlTray(
            padding: const EdgeInsets.all(Space.xs),
            child: LayoutBuilder(builder: actions),
          );
          // Stack progress above the action dock on normal windows so long
          // chapter titles, the scrubber and full action labels breathe.
          // Only collapse side-by-side in short landscape viewports.
          final compactSlot = Space.target + Space.xs;
          final compactWidth = compactSlot * count + Space.sm;
          if (short &&
              innerWidth >= 540 &&
              innerWidth - compactWidth - Space.sm >= 320) {
            return Padding(
              padding: EdgeInsets.fromLTRB(
                horizontal,
                Space.xs,
                horizontal,
                Space.sm,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: progress),
                  const SizedBox(width: Space.sm),
                  SizedBox(width: compactWidth, child: dock),
                ],
              ),
            );
          }
          return Padding(
            padding: EdgeInsets.fromLTRB(
              horizontal,
              Space.sm,
              horizontal,
              Space.md,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                progress,
                const SizedBox(height: Space.sm),
                dock,
              ],
            ),
          );
        },
      ),
    );
  }
}
