import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../security_controller.dart';

/// Reveals are scoped to one image in one foreground session.
class CoveredArt extends StatefulWidget {
  const CoveredArt({super.key, required this.child});
  final Widget child;
  @override
  State<CoveredArt> createState() => _CoveredArtState();
}

class _CoveredArtState extends State<CoveredArt> {
  int? _revealed;
  @override
  Widget build(BuildContext context) {
    final controller = SecurityScope.maybeOf(context);
    if (controller == null ||
        !controller.ready ||
        !controller.profile.hideCovers ||
        _revealed == controller.coverSession) {
      return ExcludeSemantics(child: widget.child);
    }
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: context.l10n.shelfRevealCover,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _revealed = controller.coverSession),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ImageFiltered(
              imageFilter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
              child: widget.child,
            ),
            ColoredBox(color: colors.surface.withValues(alpha: .6)),
            Center(
              child: Icon(
                Icons.visibility_off_outlined,
                color: colors.onSurface,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
