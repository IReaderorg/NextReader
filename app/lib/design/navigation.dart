import 'dart:async';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/semantics.dart' as semantics show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/l10n/app_strings.dart';

import 'theme.dart';
import 'chapter_body.dart' show ReadingScope;

enum ReaderTab {
  library(Icons.book_rounded),
  updates(Icons.new_releases_rounded),
  history(Icons.history_rounded),
  sources(Icons.inventory_2_rounded),
  more(Icons.more_horiz_rounded);

  const ReaderTab(this.icon);
  final IconData icon;
  String title(AppStrings strings) => switch (this) {
    ReaderTab.library => strings.library,
    ReaderTab.updates => strings.updates,
    ReaderTab.history => strings.history,
    ReaderTab.sources => strings.sources,
    ReaderTab.more => strings.more,
  };

  String shortcutTitle(AppStrings strings) => switch (this) {
    ReaderTab.library => strings.filter,
    ReaderTab.updates => strings.downloads,
    ReaderTab.history => strings.continueReading,
    ReaderTab.sources => strings.sourceHubSearchAll,
    ReaderTab.more => strings.settings,
  };
}

/// The original five IReader destinations, shared by the tablet rail and phone bar.
/// Adapted from IrisBottomNavPill. See assets/licenses/iris.
class ReaderNavigation extends StatefulWidget {
  const ReaderNavigation({
    super.key,
    required this.selected,
    required this.onSelect,
    this.onShortcut,
    this.rail = false,
  });
  final ReaderTab selected;
  final ValueChanged<ReaderTab> onSelect;
  final ValueChanged<ReaderTab>? onShortcut;
  final bool rail;

  @override
  State<ReaderNavigation> createState() => _ReaderNavigationState();
}

class _ReaderNavigationState extends State<ReaderNavigation> {
  ReaderTab? _previous;
  Timer? _window;

  void _clear() {
    _window?.cancel();
    _window = null;
    _previous = null;
  }

  @override
  void didUpdateWidget(ReaderNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != _previous || widget.onShortcut == null) _clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  void _shortcut(ReaderTab item) {
    _clear();
    widget.onShortcut?.call(item);
  }

  void _activate(ReaderTab item) {
    // Let InkWell resolve every activation immediately. Waiting for the
    // double-tap gesture arena would also delay ordinary tab changes.
    if (_previous == item && widget.onShortcut != null) {
      _shortcut(item);
      return;
    }
    _clear();
    if (widget.onShortcut != null) {
      _previous = item;
      _window = Timer(kDoubleTapTimeout, _clear);
    }
    widget.onSelect(item);
  }

  @override
  Widget build(BuildContext context) {
    final showHistory = ReadingScope.maybeOf(context)?.showHistoryTab ?? true;
    final destinations = showHistory
        ? ReaderTab.values
        : ReaderTab.values.where((item) => item != ReaderTab.history);
    if (widget.rail) {
      // Only the visible rail buttons participate. Grow for translated labels
      // in fixed steps so a change of selection does not shift the shelf.
      return ConstrainedBox(
        constraints: const BoxConstraints(minWidth: 96, maxWidth: 144),
        child: IntrinsicWidth(
          stepWidth: 24,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Space.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final item in destinations)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _destination(context, item),
                  ),
              ],
            ),
          ),
        ),
      );
    }
    return RepaintBoundary(
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            children: [
              for (final item in destinations)
                Expanded(child: _destination(context, item)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _destination(BuildContext context, ReaderTab item) {
    final active = widget.selected == item;
    final name = item.title(context.l10n);
    final palette = Theme.of(context).colorScheme;
    final color = active
        ? widget.rail
              ? palette.onPrimary
              : palette.onSurface
        : palette.onSurfaceVariant;
    final radius = widget.rail ? Space.pill : BorderRadius.circular(20);
    final label = Theme.of(context).textTheme.labelMedium?.copyWith(
      color: color,
      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
    );
    return Semantics(
      selected: active,
      button: true,
      label: name,
      customSemanticsActions: widget.onShortcut == null
          ? null
          : {
              semantics.CustomSemanticsAction(
                label: item.shortcutTitle(context.l10n),
              ): () =>
                  _shortcut(item),
            },
      child: Tooltip(
        message: name,
        excludeFromSemantics: true,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          decoration: BoxDecoration(
            borderRadius: radius,
            color: !active
                ? Colors.transparent
                : widget.rail
                ? palette.primary
                : palette.primary.withValues(alpha: .09),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: radius,
              onTap: () => _activate(item),
              child: ExcludeSemantics(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      vertical: 5,
                      horizontal: widget.rail ? Space.sm : 0,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (widget.rail)
                          Icon(item.icon, color: color, size: 24)
                        else
                          DecoratedBox(
                            decoration: BoxDecoration(
                              color: active
                                  ? palette.primary.withValues(alpha: .14)
                                  : Colors.transparent,
                              borderRadius: Space.pill,
                            ),
                            child: SizedBox(
                              width: 40,
                              height: 34,
                              child: Icon(
                                item.icon,
                                color:
                                    active &&
                                        !MediaQuery.highContrastOf(context)
                                    ? palette.primary
                                    : color,
                                size: 22,
                              ),
                            ),
                          ),
                        const SizedBox(height: 2),
                        if (MediaQuery.textScalerOf(context).scale(12) <= 18)
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: label,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HomeToolbar extends StatelessWidget {
  static const maxSearchLength = 200;

  const HomeToolbar(
    this.title, {
    super.key,
    this.actions = const [],
    this.onSearch,
    this.onClose,
    this.leading,
    this.controller,
    this.onSubmit,
    this.onClear,
    this.hint,
  });
  final String title;
  final String? hint;
  final List<Widget> actions;
  final Widget? leading;
  final TextEditingController? controller;
  final ValueChanged<String>? onSearch, onSubmit;
  final VoidCallback? onClose, onClear;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final searching = onClose != null;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Padding(
        padding: EdgeInsetsDirectional.only(
          start: searching || leading != null ? 4 : 16,
          end: 4,
        ),
        child: Row(
          children: [
            if (searching) ...[
              IconButton(
                tooltip: context.l10n.shelfCloseSearch,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: onClose,
              ),
              Expanded(
                child: TextField(
                  autofocus: true,
                  controller: controller,
                  onChanged: onSearch,
                  onSubmitted: onSubmit,
                  maxLength: onSubmit == null ? null : maxSearchLength,
                  textInputAction: TextInputAction.search,
                  decoration: InputDecoration(
                    hintText: hint ?? context.l10n.search,
                    counterText: '',
                    suffixIcon: onClear == null
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear_rounded),
                            tooltip: context.l10n.clear,
                            onPressed: onClear,
                          ),
                    isDense: true,
                    border: const OutlineInputBorder(
                      borderRadius: Space.pill,
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: Space.md),
            ] else ...[
              ?leading,
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              ...actions,
            ],
          ],
        ),
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(
    this.title, {
    super.key,
    this.count,
    this.icon,
    this.color,
  });
  final String title;
  final int? count;
  final IconData? icon;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent =
        color ??
        (icon != null
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurfaceVariant);
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18, color: accent),
              const SizedBox(width: 8),
            ],
            Flexible(
              child: Text(
                title,
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
            ),
            const SizedBox(width: 10),
            const Expanded(child: Divider()),
            if (count != null) ...[
              const SizedBox(width: 10),
              CountBadge(count!),
            ],
          ],
        ),
      ),
    );
  }
}

class CountBadge extends StatelessWidget {
  const CountBadge(this.count, {super.key, this.color});
  final int count;
  final Color? color;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = color ?? theme.colorScheme.primary;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: foreground.withValues(alpha: .1),
        borderRadius: Space.pill,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          context.l10n.formatNumber(count),
          style: theme.textTheme.labelMedium?.copyWith(color: foreground),
        ),
      ),
    );
  }
}
