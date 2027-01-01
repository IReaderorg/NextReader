import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'motion.dart';
import 'theme.dart';

bool showKeyboardHints(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.windows ||
      TargetPlatform.macOS ||
      TargetPlatform.linux => true,
      _ => false,
    };

String homeShortcut(BuildContext context, String key) {
  final labels = context.l10n;
  return switch (Theme.of(context).platform) {
    TargetPlatform.macOS || TargetPlatform.iOS => labels.appHomeCommand(key),
    _ => labels.appHomeCtrl(key),
  };
}

final class CommandAction {
  const CommandAction({
    required this.title,
    this.subtitle = '',
    required this.icon,
    this.shortcut,
    this.category = '',
    required this.onSelected,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final String? shortcut;
  final String category;
  final VoidCallback onSelected;

  String _group(AppStrings labels) =>
      category.isEmpty ? labels.commandActions : category;
}

class CommandPage {
  const CommandPage(this.actions, {this.next});
  final List<CommandAction> actions;
  final Future<CommandPage> Function()? next;
}

Future<void> showCommandPalette(
  BuildContext context, {
  required List<CommandAction> actions,
  Future<CommandPage> Function(String)? search,
  bool Function()? active,
  Listenable? policy,
}) async {
  final chosen = await showDialog<CommandAction>(
    context: context,
    builder: (_) => CommandPaletteDialog(
      actions: actions,
      search: search,
      active: active,
      policy: policy,
    ),
  );
  if (chosen == null) return;
  await Future<void>.delayed(Duration.zero);
  if (context.mounted && active?.call() != false) chosen.onSelected();
}

Future<void> showKeyboardShortcutsDialog(
  BuildContext context,
) => showDialog<void>(
  context: context,
  builder: (dialog) {
    final labels = dialog.l10n;
    return AlertDialog(
      title: Text(labels.appHomeShortcuts),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ShortcutRow(homeShortcut(context, 'K'), labels.shortcutPalette),
            _ShortcutRow(homeShortcut(context, '/'), labels.shortcutKeyboard),
            _ShortcutRow(homeShortcut(context, '1..5'), labels.shortcutTabs),
            _ShortcutRow(homeShortcut(context, 'F'), labels.appHomeFind),
            _ShortcutRow(homeShortcut(context, 'O'), labels.appHomeImportBooks),
            _ShortcutRow(
              labels.shortcutSelectionKeys,
              labels.shortcutSelection,
            ),
            const Divider(height: 20),
            _ShortcutRow(labels.shortcutForwardKeys, labels.shortcutForward),
            _ShortcutRow(labels.shortcutBackKeys, labels.shortcutBackward),
            _ShortcutRow(labels.shortcutChapterKeys, labels.shortcutPage),
            _ShortcutRow(
              labels.appHomeCtrl(labels.shortcutChapterKeys),
              labels.shortcutChapter,
            ),
            _ShortcutRow(labels.shortcutJumpKeys, labels.shortcutJump),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(labels.close),
        ),
      ],
    );
  },
);

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow(this.keys, this.description);
  final String keys;
  final String description;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.md,
        runSpacing: Space.xs,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(
                keys,
                textDirection: TextDirection.ltr,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Text(description, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class CommandPaletteDialog extends StatefulWidget {
  const CommandPaletteDialog({
    super.key,
    required this.actions,
    this.search,
    this.active,
    this.policy,
  });
  final List<CommandAction> actions;
  final Future<CommandPage> Function(String)? search;
  final bool Function()? active;
  final Listenable? policy;

  @override
  State<CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<CommandPaletteDialog>
    with WidgetsBindingObserver {
  final _query = TextEditingController();
  final _scroll = ScrollController();
  final _highlight = GlobalKey();
  final _selected = ValueNotifier<int>(-1);
  var _results = <CommandAction>[];
  Timer? _timer;
  int _revision = 0;
  bool _reading = false, _failed = false, _closed = false;
  bool get _pending => _reading || _timer?.isActive == true;
  Future<CommandPage> Function()? _next;
  ModalRoute<dynamic>? _route;

  bool get _active =>
      mounted &&
      !_closed &&
      widget.active?.call() != false &&
      _route?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.policy?.addListener(_checkPolicy);
    _schedule();
  }

  @override
  void didUpdateWidget(CommandPaletteDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.policy, oldWidget.policy)) {
      oldWidget.policy?.removeListener(_checkPolicy);
      widget.policy?.addListener(_checkPolicy);
    }
    if (!_closed &&
        (widget.search != oldWidget.search ||
            !identical(widget.policy, oldWidget.policy))) {
      _schedule();
    }
    _checkPolicy();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (widget.search != null && state == AppLifecycleState.detached)
      _dismiss();
  }

  void _checkPolicy() {
    if (widget.active?.call() == false) _dismiss();
  }

  void _dismiss() {
    if (_closed || !mounted) return;
    _timer?.cancel();
    _revision++;
    setState(() {
      _closed = true;
      _results = [];
      _next = null;
      _query.clear();
    });
    final route = _route;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && route?.isActive == true) {
        route!.navigator?.removeRoute(route);
      }
    });
  }

  void _schedule() {
    _timer?.cancel();
    final revision = ++_revision;
    _results = [];
    _selected.value = -1;
    _failed = false;
    final search = widget.search;
    final query = _query.text.trim();
    // An empty query intentionally includes the first library page.
    _next = search == null ? null : () => search(query);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (search == null) return;
    _timer = Timer(const Duration(milliseconds: 220), () {
      if (revision != _revision || !_active) return;
      _timer = null;
      unawaited(_load());
    });
  }

  Future<void> _load() async {
    final next = _next;
    if (next == null || _pending || !_active) return;
    final revision = _revision;
    setState(() {
      _reading = true;
      _failed = false;
    });
    try {
      final page = await next();
      if (revision != _revision || !_active) return;
      _results.addAll(page.actions);
      _next = page.next;
    } catch (_) {
      if (revision == _revision && _active) _failed = true;
    } finally {
      _reading = false;
      if (mounted && !_closed) {
        if (revision == _revision) {
          setState(() {});
        } else if (_active && !_pending) {
          // A native read can't be interrupted. Only the newest request
          // survives, and only after its own debounce interval has elapsed.
          unawaited(_load());
        }
      }
    }
  }

  Widget _tail(AppStrings labels) {
    if (_failed) {
      return ListTile(
        title: Text(labels.shelfLoadFailed),
        trailing: IconButton(
          icon: const Icon(Icons.refresh),
          tooltip: labels.retry,
          onPressed: _load,
        ),
      );
    }
    if (!_pending) {
      final revision = _revision;
      final next = _next;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (revision == _revision && identical(next, _next) && !_failed) {
          unawaited(_load());
        }
      });
    }
    return const Padding(
      padding: EdgeInsets.all(Space.md),
      child: LoadingBar(),
    );
  }

  double _selectionOffset = 0;

  void _move(int step, int count) {
    if (count == 0 || !_active) return;
    final previous = _selected.value;
    final target = (previous + step).clamp(0, count - 1);
    // A pointer scroll can unmount the keyboard cursor. Restore its last
    // window first so the adjacent row exists in the lazy list again.
    if (_scroll.positions.length == 1 &&
        _scroll.position.hasContentDimensions &&
        (previous < 0 || _highlight.currentContext == null)) {
      final offset = previous < 0 ? 0.0 : _selectionOffset;
      _scroll.jumpTo(
        offset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble(),
      );
    }
    _selected.value = target;
    final revision = _revision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_active || revision != _revision || target != _selected.value) {
        return;
      }
      final row = _highlight.currentContext;
      if (row == null) return;
      unawaited(Scrollable.ensureVisible(row, alignment: .5));
      if (_scroll.positions.length == 1) _selectionOffset = _scroll.offset;
    });
  }

  @override
  void dispose() {
    widget.policy?.removeListener(_checkPolicy);
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _revision++;
    _selected.dispose();
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  void _pick(CommandAction item) {
    if (!_active) return;
    _closed = true;
    _revision++;
    _timer?.cancel();
    _next = null;
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(item);
  }

  @override
  Widget build(BuildContext context) {
    if (_closed || widget.active?.call() == false) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labels = context.l10n;
    final stacked =
        MediaQuery.sizeOf(context).width < 400 ||
        MediaQuery.textScalerOf(context).scale(12) > 18;
    final query = _query.text.trim();
    final term = query.toLowerCase();
    final filtered = [
      for (final action in widget.actions)
        if (term.isEmpty ||
            action.title.toLowerCase().contains(term) ||
            action.subtitle.toLowerCase().contains(term) ||
            action._group(labels).toLowerCase().contains(term))
          action,
    ];
    final revision = _revision;
    final results = _results;
    final count = filtered.length + results.length;
    CommandAction itemAt(int index) => index < filtered.length
        ? filtered[index]
        : results[index - filtered.length];
    void submit() {
      if (revision != _revision || count == 0 || !_active) return;
      final selected = _selected.value;
      _pick(itemAt(selected >= 0 && selected < count ? selected : 0));
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): submit,
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _move(1, count),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _move(-1, count),
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540, maxHeight: 520),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _query,
                  autofocus: true,
                  textInputAction: TextInputAction.go,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: labels.commandHint,
                    suffixIcon: term.isEmpty
                        ? null
                        : IconButton(
                            tooltip: labels.clear,
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _query.clear();
                              setState(_schedule);
                            },
                          ),
                  ),
                  onChanged: (_) => setState(_schedule),
                  onSubmitted: (_) => submit(),
                ),
                const SizedBox(height: Space.sm),
                Flexible(
                  child: count == 0 && _next == null
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              labels.commandEmpty(query),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: _scroll,
                          shrinkWrap: widget.search == null,
                          itemCount: count + (_next == null ? 0 : 1),
                          itemBuilder: (context, index) {
                            if (index == count) return _tail(labels);
                            final item = itemAt(index);
                            final trailing = item.shortcut != null
                                ? DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      child: Text(
                                        item.shortcut!,
                                        textDirection: TextDirection.ltr,
                                        style: theme.textTheme.labelSmall,
                                      ),
                                    ),
                                  )
                                : Text(
                                    item._group(labels),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  );
                            final title = Text(
                              item.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            );
                            final subtitle = item.subtitle.isEmpty && !stacked
                                ? null
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (item.subtitle.isNotEmpty)
                                        Text(
                                          item.subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      if (stacked) trailing,
                                    ],
                                  );
                            return ValueListenableBuilder<int>(
                              valueListenable: _selected,
                              child: stacked
                                  ? null
                                  : ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 132,
                                      ),
                                      child: trailing,
                                    ),
                              builder: (context, selected, suffix) => ListTile(
                                key: index == selected ? _highlight : null,
                                selected: index == selected,
                                dense: true,
                                shape: const RoundedRectangleBorder(
                                  borderRadius: BorderRadius.all(
                                    Radius.circular(12),
                                  ),
                                ),
                                leading: Icon(item.icon, size: 20),
                                title: title,
                                subtitle: subtitle,
                                trailing: suffix,
                                onTap: () {
                                  if (revision == _revision) _pick(item);
                                },
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
