import 'package:material_ui/material_ui.dart';

/// Sheet-shaped controls stay attached to the bottom without blocking the page.
class ReadingBottomBar extends StatelessWidget {
  const ReadingBottomBar({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomCenter,
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: Theme.of(context).bottomSheetTheme.shape,
        clipBehavior: Clip.antiAlias,
        elevation: 3,
        child: SafeArea(top: false, child: child),
      ),
    ),
  );
}
