import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerScrollEvent, PointerSignalEvent;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'theme.dart';
import 'open_book.dart';

Future<void> copyText(
  BuildContext context,
  String text, {
  String? success,
  VoidCallback? onFailure,
}) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) notify(context, success ?? context.l10n.copied);
  } catch (_) {
    if (!context.mounted) return;
    if (onFailure != null) {
      onFailure();
    } else {
      notify(context, context.l10n.copyFailed);
    }
  }
}

/// Display a book, author or category name without changing the supplied
/// text. Its reading direction is independent of the surrounding layout.
class MetadataLabel extends StatelessWidget {
  const MetadataLabel(this.text, {super.key, this.maxLines = 1, this.style});

  final String text;
  final int maxLines;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: style,
    textDirection: context.labelDirection(text),
    textAlign: Directionality.of(context) == TextDirection.rtl
        ? TextAlign.right
        : TextAlign.left,
    maxLines: maxLines,
    overflow: TextOverflow.ellipsis,
  );
}

class BrandMark extends StatelessWidget {
  const BrandMark({super.key, this.size = 32}) : _asset = 'assets/mark.png';
  const BrandMark.foreground({super.key, this.size = 32})
    : _asset = 'assets/mark_foreground.png';
  final String _asset;
  final double size;
  @override
  Widget build(BuildContext context) => Image.asset(
    _asset,
    width: size,
    height: size,
    excludeFromSemantics: true,
  );
}

class EmptyPanel extends StatelessWidget {
  const EmptyPanel({
    super.key,
    required this.title,
    required this.message,
    this.action,
    this.icon,
    this.illustration,
  });
  final String title;
  final String message;
  final Widget? action;
  final IconData? icon;
  final Widget? illustration;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Space.section),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              illustration ?? OpenBookIllustration(badge: icon),
              const SizedBox(height: Space.page),
              Text(
                title,
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: Space.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 288),
                child: Text(
                  message,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
              if (action != null) ...[
                const SizedBox(height: Space.xl),
                action!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

void notify(
  BuildContext context,
  String message, {
  SnackBarBehavior behavior = SnackBarBehavior.floating,
}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), behavior: behavior));
}

Future<T?> sheet<T>(
  BuildContext context,
  Widget child, {
  bool enableDrag = true,
}) => showModalBottomSheet<T>(
  context: context,
  enableDrag: enableDrag,
  showDragHandle: enableDrag ? null : false,
  isScrollControlled: true,
  useSafeArea: true,
  constraints: const BoxConstraints(maxWidth: 620),
  builder: (context) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .82,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: child,
      ),
    ),
  ),
);

Future<bool> confirmReaderAction(
  BuildContext context,
  String title,
  String detail, {
  String? action,
  ValueChanged<ModalRoute<dynamic>>? onRoute,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) {
        onRoute?.call(ModalRoute.of(context)!);
        return AlertDialog(
          // Keep room for the 280 dp dialog when 40 dp side insets won't fit.
          insetPadding: MediaQuery.sizeOf(context).width < 360
              ? const EdgeInsets.all(Space.lg)
              : null,
          title: Text(title),
          content: Text(detail),
          scrollable: true,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(action ?? context.l10n.remove),
            ),
          ],
        );
      },
    ) ??
    false;

class ActionTile extends StatelessWidget {
  const ActionTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.showChevron = true,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final bool showChevron;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => ListTile(
    minTileHeight: Space.target,
    leading: Icon(icon),
    title: Text(title),
    subtitle: subtitle == null ? null : Text(subtitle!),
    enabled: onTap != null,
    onTap: onTap,
    shape: const RoundedRectangleBorder(borderRadius: Space.control),
    trailing: showChevron ? const Icon(Icons.chevron_right_rounded) : null,
  );
}

class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.children});
  final List<Widget> children;

  static const _divider = Divider(height: 1, indent: 56, endIndent: Space.lg);

  static Widget _surface(
    BuildContext context, {
    required Widget child,
    bool first = true,
    bool last = true,
  }) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    borderRadius: BorderRadius.vertical(
      top: first ? Space.card.topLeft : Radius.zero,
      bottom: last ? Space.card.bottomLeft : Radius.zero,
    ),
    clipBehavior: Clip.antiAlias,
    child: child,
  );

  @override
  Widget build(BuildContext context) => _surface(
    context,
    child: Column(
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0) _divider,
          child,
        ],
      ],
    ),
  );
}

/// A [SettingsGroup] for long lists. Only the outer rows have rounded edges.
class SliverSettingsGroup extends StatelessWidget {
  const SliverSettingsGroup({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  @override
  Widget build(BuildContext context) => SliverList.builder(
    itemCount: itemCount,
    itemBuilder: (context, i) => SettingsGroup._surface(
      context,
      first: i == 0,
      last: i == itemCount - 1,
      child: Column(
        children: [if (i > 0) SettingsGroup._divider, itemBuilder(context, i)],
      ),
    ),
  );
}

class _HorizontalScrollBehavior extends MaterialScrollBehavior {
  const _HorizontalScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    ...super.dragDevices,
    PointerDeviceKind.mouse,
  };
}

/// Enables mouse-drag, Shift+wheel, and an interactive scrollbar on horizontal
/// picker strips (paper swatches, themes, reading presets) across desktop/web.
class HorizontalScrollStrip extends StatefulWidget {
  const HorizontalScrollStrip({super.key, required this.builder});

  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  @override
  State<HorizontalScrollStrip> createState() => _HorizontalScrollStripState();
}

class _HorizontalScrollStripState extends State<HorizontalScrollStrip> {
  static const _behavior = _HorizontalScrollBehavior();
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_controller.hasClients) return;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    final raw = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : shift
        ? event.scrollDelta.dy
        : 0.0;
    if (raw == 0) return;
    final pos = _controller.position;
    if (pos.maxScrollExtent <= 0) return;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final delta = rtl ? -raw : raw;
    final next = (pos.pixels + delta).clamp(
      pos.minScrollExtent,
      pos.maxScrollExtent,
    );
    if ((next - pos.pixels).abs() > .5) {
      pos.jumpTo(next.toDouble());
    }
  }

  @override
  Widget build(BuildContext context) {
    final desktop =
        kIsWeb ||
        switch (defaultTargetPlatform) {
          TargetPlatform.windows ||
          TargetPlatform.macOS ||
          TargetPlatform.linux => true,
          _ => false,
        };
    return Scrollbar(
      controller: _controller,
      thumbVisibility: desktop,
      interactive: true,
      thickness: 4,
      radius: const Radius.circular(4),
      child: ScrollConfiguration(
        behavior: _behavior.copyWith(scrollbars: false),
        child: Listener(
          onPointerSignal: _onPointerSignal,
          child: widget.builder(context, _controller),
        ),
      ),
    );
  }
}
