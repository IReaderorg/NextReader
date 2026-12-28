import 'package:material_ui/material_ui.dart';

import 'theme.dart';

bool _isInkSurface(ColorScheme colors) =>
    colors.surface == colors.surfaceContainerHighest;

/// Shared hairline border for floating reader and media overlays.
Color readingOverlayBorderColor(BuildContext context, {double alpha = .42}) {
  final colors = Theme.of(context).colorScheme;
  final highContrast = MediaQuery.highContrastOf(context);
  return _isInkSurface(colors) || highContrast
      ? colors.outline
      : colors.outlineVariant.withValues(alpha: alpha);
}

/// Shared surface decoration for inset scrubber and action trays.
BoxDecoration readingTrayDecoration(
  BuildContext context, {
  double radius = 18,
  Color? color,
}) {
  final colors = Theme.of(context).colorScheme;
  return BoxDecoration(
    color: color ?? colors.surfaceContainer,
    borderRadius: BorderRadius.all(Radius.circular(radius)),
    border: Border.all(color: readingOverlayBorderColor(context, alpha: .32)),
  );
}

/// Shared rounded-bottom top chrome shape mirroring [ReadingBottomBar].
ShapeBorder readingTopBarShape(BuildContext context, {double radius = 24}) =>
    RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(bottom: Radius.circular(radius)),
      side: BorderSide(color: readingOverlayBorderColor(context)),
    );

/// Shared tactile slider styling for reader, image, and story scrubbers.
SliderThemeData readingSliderTheme(BuildContext context) {
  final colors = Theme.of(context).colorScheme;
  final highContrast = MediaQuery.highContrastOf(context);
  return SliderTheme.of(context).copyWith(
    trackHeight: 8,
    activeTrackColor: colors.primary,
    inactiveTrackColor: _isInkSurface(colors) || highContrast
        ? colors.outline.withValues(alpha: .28)
        : colors.surfaceContainerHighest,
    thumbColor: colors.primary,
    overlayColor: colors.primary.withValues(alpha: .14),
    thumbShape: const RoundSliderThumbShape(
      enabledThumbRadius: 9,
      elevation: 0,
      pressedElevation: 0,
    ),
    overlayShape: const RoundSliderOverlayShape(overlayRadius: 18),
    trackShape: const RoundedRectSliderTrackShape(),
    activeTickMarkColor: Colors.transparent,
    inactiveTickMarkColor: Colors.transparent,
  );
}

/// Rounded inset surface used for grouped scrubber and transport rows.
class ReadingControlTray extends StatelessWidget {
  const ReadingControlTray({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.radius = 18,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainer,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(radius)),
      side: BorderSide(color: readingOverlayBorderColor(context, alpha: .32)),
    ),
    clipBehavior: Clip.antiAlias,
    child: padding == EdgeInsets.zero
        ? child
        : Padding(padding: padding, child: child),
  );
}

/// Compact visual capsule inside a full-size accessible button target.
class ReadingPillBadge extends StatelessWidget {
  const ReadingPillBadge({
    super.key,
    required this.child,
    this.backgroundColor,
    this.padding = const EdgeInsets.symmetric(
      horizontal: Space.md,
      vertical: 6,
    ),
  });

  final Widget child;
  final Color? backgroundColor;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor ?? colors.secondaryContainer,
        borderRadius: Space.pill,
        border: Border.all(
          color: readingOverlayBorderColor(context, alpha: .35),
        ),
      ),
      child: Padding(padding: padding, child: child),
    );
  }
}

/// Signals compact quick-sheet containers where secondary sections collapse.
class CollapsibleSettingsScope extends InheritedWidget {
  const CollapsibleSettingsScope({
    super.key,
    required this.collapseSecondary,
    required super.child,
  });

  final bool collapseSecondary;

  static bool shouldCollapse(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<CollapsibleSettingsScope>()
          ?.collapseSecondary ??
      false;

  @override
  bool updateShouldNotify(CollapsibleSettingsScope oldWidget) =>
      collapseSecondary != oldWidget.collapseSecondary;
}

/// Expandable framed section for secondary settings inside quick sheets.
class CollapsibleSettingsCard extends StatefulWidget {
  const CollapsibleSettingsCard({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
    this.subtitle,
    this.initiallyExpanded = false,
    this.storageId,
    this.searchLabels = const [],
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final List<Widget> children;
  final bool initiallyExpanded;
  final Object? storageId;
  final List<String> searchLabels;

  @override
  State<CollapsibleSettingsCard> createState() =>
      CollapsibleSettingsCardState();
}

class CollapsibleSettingsCardState extends State<CollapsibleSettingsCard> {
  late bool _expanded;
  bool _restored = false;

  bool get expanded => _expanded;

  @override
  void initState() {
    super.initState();
    _expanded = widget.initiallyExpanded;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_restored) return;
    _restored = true;
    final stored = widget.storageId == null
        ? null
        : PageStorage.maybeOf(context)
              ?.readState(context, identifier: widget.storageId);
    if (stored is bool) _expanded = stored;
  }

  void _setExpanded(bool value) {
    if (_expanded == value) return;
    setState(() => _expanded = value);
    if (widget.storageId != null) {
      PageStorage.maybeOf(context)
          ?.writeState(context, value, identifier: widget.storageId);
    }
  }

  /// Programmatically reveal collapsed contents (for example from settings search).
  void expand() => _setExpanded(true);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final duration = reduce ? Duration.zero : const Duration(milliseconds: 160);
    return ReadingControlTray(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            child: InkWell(
              onTap: () => _setExpanded(!_expanded),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.md,
                    vertical: Space.sm,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        widget.icon,
                        size: 20,
                        color: _expanded
                            ? colors.primary
                            : colors.onSurfaceVariant,
                      ),
                      const SizedBox(width: Space.md),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              widget.title,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: colors.onSurface,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (!_expanded &&
                                widget.subtitle != null &&
                                widget.subtitle!.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                widget.subtitle!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: Space.sm),
                      AnimatedRotation(
                        turns: _expanded ? .5 : 0,
                        duration: duration,
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.expand_more_rounded,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            Divider(
              height: 1,
              thickness: 1,
              color: readingOverlayBorderColor(context, alpha: .25),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.md,
                Space.sm,
                Space.md,
                Space.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: widget.children,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Sheet-shaped controls stay attached to the bottom without blocking the page.
class ReadingBottomBar extends StatelessWidget {
  const ReadingBottomBar({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final ink = _isInkSurface(colors);
    return Align(
      alignment: Alignment.bottomCenter,
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Material(
          color: colors.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            side: BorderSide(color: readingOverlayBorderColor(context)),
          ),
          clipBehavior: Clip.antiAlias,
          elevation: ink ? 0 : 4,
          shadowColor: colors.shadow.withValues(alpha: .4),
          child: SafeArea(top: false, child: child),
        ),
      ),
    );
  }
}
