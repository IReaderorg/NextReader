import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/semantics.dart' as semantics show CustomSemanticsAction;
import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/l10n/app_strings.dart';

import 'theme.dart';
import 'chapter_body.dart' show ReadingScope;
import 'motion.dart' show activeMotion;

/// Keep the status above every route, including the reader and modal sheets.
/// The navigator stays in the same subtree when the mode changes.
class IncognitoFrame extends StatelessWidget {
  const IncognitoFrame({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final active = ReadingScope.maybeOf(context)?.incognito == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (active) const _IncognitoBanner(),
        Expanded(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final media = MediaQuery.of(context);
              return MediaQuery(
                data: active
                    ? media
                          .removePadding(removeTop: true)
                          .copyWith(size: bounds.biggest)
                    : media,
                child: child,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _IncognitoBanner extends StatelessWidget {
  const _IncognitoBanner();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark =
        ThemeData.estimateBrightnessForColor(colors.inverseSurface) ==
        Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
      child: Semantics(
        key: const Key('incognito-banner'),
        container: true,
        liveRegion: true,
        child: Material(
          color: colors.inverseSurface,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.lg,
                vertical: Space.sm,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.visibility_off_outlined,
                    size: 18,
                    color: colors.onInverseSurface,
                  ),
                  const SizedBox(width: Space.sm),
                  Flexible(
                    child: Text(
                      context.l10n.incognitoMode,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onInverseSurface,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Switch tabs immediately. Move the incoming surface only, keeping one
/// active focus tree, one Back handler and one set of list subscriptions.
class ReaderTabTransition extends StatefulWidget {
  const ReaderTabTransition({
    super.key,
    required this.selected,
    required this.child,
  });

  final ReaderTab selected;
  final Widget child;

  @override
  State<ReaderTabTransition> createState() => _ReaderTabTransitionState();
}

class _ReaderTabTransitionState extends State<ReaderTabTransition>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  Animation<Offset> _offset = const AlwaysStoppedAnimation(Offset.zero);
  bool _animated = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animated = activeMotion(context);
    if (!_animated && _controller?.isAnimating == true) _controller!.value = 1;
  }

  @override
  void didUpdateWidget(ReaderTabTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected == oldWidget.selected || !_animated) return;
    final forward = widget.selected.index > oldWidget.selected.index;
    final controller = _controller ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 155),
      value: 1,
    );
    _offset = controller.drive(
      Tween<Offset>(
        begin: Offset(forward ? .022 : -.022, 0),
        end: Offset.zero,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
    );
    controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRect(
    child: SlideTransition(
      position: _offset,
      textDirection: Directionality.of(context),
      child: RepaintBoundary(child: widget.child),
    ),
  );
}

enum ReaderTab {
  library(Icons.book_rounded),
  updates(Icons.new_releases_rounded),
  history(Icons.history_rounded),
  sources(Icons.inventory_2_rounded),
  more(Icons.more_horiz_rounded);

  const ReaderTab(this.icon);
  final IconData icon;

  IconData get _outline => switch (this) {
    ReaderTab.library => Icons.book_outlined,
    ReaderTab.updates => Icons.new_releases_outlined,
    ReaderTab.sources => Icons.inventory_2_outlined,
    ReaderTab.history || ReaderTab.more => icon,
  };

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

/// Share one accessible destination and shortcut handler across bar and rail.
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

class _ReaderNavigationState extends State<ReaderNavigation>
    with SingleTickerProviderStateMixin {
  ReaderTab? _previous;
  Timer? _window;
  AnimationController? _indicator;
  Map<ReaderTab, double> _from = const {};
  bool _animated = false;

  void _clear() {
    _window?.cancel();
    _window = null;
    _previous = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animated = activeMotion(context);
    if (!_animated) {
      if (_indicator?.isAnimating == true) _indicator!.value = 1;
      _from = const {};
    }
  }

  @override
  void didUpdateWidget(ReaderNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != _previous || widget.onShortcut == null) _clear();
    if (!_animated || widget.selected == oldWidget.selected) return;
    final controller = _indicator ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
      value: 1,
    );
    // Sample an interrupted fade once per selection. Rapid taps continue
    // from the visible strengths without bringing back a previous highlight.
    final t = Curves.easeOutCubic.transform(controller.value);
    _from = {
      for (final item in ReaderTab.values)
        item:
            (_from[item] ?? 0.0) * (1.0 - t) +
            (item == oldWidget.selected ? t : 0.0),
    };
    controller.forward(from: 0);
  }

  @override
  void dispose() {
    _clear();
    _indicator?.dispose();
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
    final settings = ReadingScope.maybeOf(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final small = size.height < 460;
    final labelSize = MediaQuery.textScalerOf(context).scale(12);
    final showLabels = widget.rail
        ? !small || (size.height >= 340 && labelSize <= 18)
        : labelSize <= 18 && size.height >= 360;
    final contrast =
        MediaQuery.highContrastOf(context) ||
        colors.surface == colors.surfaceContainerHighest;
    final destinations = [
      for (final item in ReaderTab.values)
        if (item != ReaderTab.history || (settings?.showHistoryTab ?? true))
          _destination(
            context,
            item,
            showLabels: showLabels,
            compact: small,
            contrast: contrast,
            feedback: settings?.hapticsDisabled != true,
          ),
    ];
    if (widget.rail) {
      // Keep the shelf stable when labels or selected weights change. A short
      // landscape window can scroll the rail independently of the book list.
      final width = !showLabels || size.width < Space.rail
          ? 80.0
          : labelSize > 15
          ? 120.0
          : 96.0;
      return RepaintBoundary(
        child: SizedBox(
          width: width,
          child: Material(
            color: theme.navigationRailTheme.backgroundColor ?? colors.surface,
            child: LayoutBuilder(
              builder: (context, constraints) => SingleChildScrollView(
                primary: false,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: constraints.hasBoundedHeight
                        ? constraints.maxHeight
                        : 0,
                  ),
                  child: Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: Space.xs,
                      vertical: small ? Space.xs : Space.lg,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: destinations,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return RepaintBoundary(
      child: Material(
        color:
            theme.navigationBarTheme.backgroundColor ?? colors.surfaceContainer,
        child: SafeArea(
          top: false,
          minimum: const EdgeInsets.all(Space.xs),
          child: Row(
            children: [
              for (final destination in destinations)
                Expanded(child: destination),
            ],
          ),
        ),
      ),
    );
  }

  Widget _highlight(ReaderTab item, Color color, Widget icon) {
    final target = widget.selected == item ? 1.0 : 0.0;
    final start = _from[item] ?? target;
    final controller = _indicator;
    final pill = BoxDecoration(color: color, borderRadius: Space.pill);
    if (controller == null || !controller.isAnimating || start == target) {
      return target == 0 ? icon : DecoratedBox(decoration: pill, child: icon);
    }
    // Only the pill's opacity changes. Its icon, label and touch target
    // keep their layout throughout the animation.
    return Stack(
      fit: StackFit.expand,
      children: [
        FadeTransition(
          opacity: controller.drive(
            Tween<double>(
              begin: start,
              end: target,
            ).chain(CurveTween(curve: Curves.easeOutCubic)),
          ),
          child: DecoratedBox(decoration: pill),
        ),
        icon,
      ],
    );
  }

  Widget _destination(
    BuildContext context,
    ReaderTab item, {
    required bool showLabels,
    required bool compact,
    required bool contrast,
    required bool feedback,
  }) {
    final active = widget.selected == item;
    final name = item.title(context.l10n);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final indicator = contrast ? colors.primary : colors.secondaryContainer;
    final selectedIcon = contrast
        ? colors.onPrimary
        : colors.onSecondaryContainer;
    final label = theme.textTheme.labelMedium?.copyWith(
      color: active ? colors.onSurface : colors.onSurfaceVariant,
      fontWeight: active ? FontWeight.w700 : FontWeight.w500,
    );
    return Semantics(
      key: ValueKey(item),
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
        child: InkWell(
          onTap: () => _activate(item),
          enableFeedback: feedback,
          borderRadius: Space.control,
          child: ExcludeSemantics(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: compact || !showLabels ? 56 : 72,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  vertical: compact ? Space.xs : Space.sm,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      width: widget.rail ? 56 : 64,
                      height: 32,
                      child: _highlight(
                        item,
                        indicator,
                        Icon(
                          active ? item.icon : item._outline,
                          size: 24,
                          color: active
                              ? selectedIcon
                              : colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (showLabels) ...[
                      const SizedBox(height: Space.xs),
                      Text(
                        name,
                        textAlign: TextAlign.center,
                        maxLines: widget.rail && !compact ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: label,
                      ),
                    ],
                  ],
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
    this.searchFocus,
    this.onSubmit,
    this.onClear,
    this.hint,
  });
  final String title;
  final String? hint;
  final List<Widget> actions;
  final Widget? leading;
  final TextEditingController? controller;
  final FocusNode? searchFocus;
  final ValueChanged<String>? onSearch, onSubmit;
  final VoidCallback? onClose, onClear;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final searching = onClose != null;
    final scaler = MediaQuery.textScalerOf(context);
    final titleSize =
        theme.appBarTheme.titleTextStyle?.fontSize ??
        theme.textTheme.titleLarge?.fontSize ??
        22.0;
    final contentHeight = searching
        ? scaler.scale(theme.textTheme.bodyLarge?.fontSize ?? 16) * 1.5 +
              Space.section
        : scaler.scale(titleSize) * 1.4 + Space.lg;
    final barHeight = math.max(
      theme.appBarTheme.toolbarHeight ?? 64.0,
      contentHeight,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // Keep full-size targets on a narrow phone, even when the library
        // exposes category, privacy, search and filter controls together.
        final actionWidth = actions.fold<double>(0, (width, child) {
          if (child is SizedBox && child.width == 0 && child.height == 0) {
            return width;
          }
          return width + (child is Tooltip ? Space.xl : Space.target);
        });
        final reserve =
            (leading == null ? Space.lg : kToolbarHeight) +
            scaler.scale(titleSize) * 2.5 +
            Space.sm;
        final wrap =
            !searching &&
            actions.isNotEmpty &&
            actionWidth + reserve > constraints.maxWidth;
        final footer = wrap
            ? PreferredSize(
                preferredSize: const Size.fromHeight(Space.target),
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    primary: false,
                    padding: const EdgeInsets.symmetric(horizontal: Space.xs),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: actions,
                    ),
                  ),
                ),
              )
            : null;
        return SizedBox(
          height: barHeight + (footer?.preferredSize.height ?? 0),
          child: AppBar(
            primary: false,
            automaticallyImplyLeading: false,
            centerTitle: false,
            toolbarHeight: barHeight,
            excludeHeaderSemantics: searching,
            leading: searching
                ? IconButton(
                    tooltip: context.l10n.shelfCloseSearch,
                    icon: const Icon(Icons.arrow_back_rounded),
                    onPressed: onClose,
                  )
                : leading,
            titleSpacing: searching || leading != null ? Space.xs : Space.lg,
            title: searching
                ? Padding(
                    padding: const EdgeInsetsDirectional.only(end: Space.sm),
                    child: _searchField(context),
                  )
                : Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: searching || wrap ? const [] : actions,
            bottom: footer,
          ),
        );
      },
    );
  }

  Widget _searchField(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return TextField(
      autofocus: true,
      // These are transient queries. Web autofill otherwise keeps a copy
      // of the submitted text accessible after this toolbar closes.
      autofillHints: null,
      controller: controller,
      focusNode: searchFocus,
      onChanged: onSearch,
      onSubmitted: onSubmit,
      maxLength: onSubmit == null ? null : maxSearchLength,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        hintText: hint ?? context.l10n.search,
        counterText: '',
        filled: true,
        fillColor: colors.surfaceContainerHigh,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: Space.page,
          vertical: Space.md,
        ),
        suffixIcon: onClear == null
            ? null
            : IconButton(
                icon: const Icon(Icons.clear_rounded),
                tooltip: context.l10n.clear,
                color: colors.onSurfaceVariant,
                onPressed: onClear,
              ),
        border: const OutlineInputBorder(
          borderRadius: Space.pill,
          borderSide: BorderSide.none,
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
    this.padding,
  });
  final String title;
  final int? count;
  final IconData? icon;
  final Color? color;
  final EdgeInsetsGeometry? padding;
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
        padding:
            padding ??
            const EdgeInsets.symmetric(
              horizontal: Space.lg,
              vertical: Space.sm,
            ),
        child: Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18, color: accent),
              const SizedBox(width: Space.sm),
            ],
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
            ),
            if (count != null) ...[
              const SizedBox(width: Space.md),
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
