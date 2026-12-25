import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../../../design/chapter_body.dart';
import '../security_controller.dart';

/// Reveals are scoped to one image in one foreground session.
class CoveredArt extends StatefulWidget {
  const CoveredArt({super.key, required this.child});
  final Widget child;
  @override
  State<CoveredArt> createState() => _CoveredArtState();
}

class _CoveredArtState extends State<CoveredArt> {
  (SecurityController, int, int)? _revealed;
  @override
  Widget build(BuildContext context) {
    final controller = SecurityScope.maybeOf(context);
    if (controller == null || !controller.hideArtwork) {
      return ExcludeSemantics(child: widget.child);
    }
    final session = (
      controller,
      controller.coverSession,
      controller.artRevision,
    );
    if (controller.sealed) {
      return ColoredBox(color: Theme.of(context).colorScheme.surface);
    }
    if (_revealed == session) {
      return ExcludeSemantics(child: widget.child);
    }
    final colors = Theme.of(context).colorScheme;
    final opaque = ReadingScope.maybeOf(context)?.reduceMotion == true;
    return Semantics(
      button: true,
      label: context.l10n.shelfRevealCover,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (!mounted ||
              controller.sealed ||
              session !=
                  (
                    controller,
                    controller.coverSession,
                    controller.artRevision,
                  )) {
            return;
          }
          setState(() => _revealed = session);
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (!opaque)
              ExcludeSemantics(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: widget.child,
                ),
              ),
            ColoredBox(
              color: colors.surface.withValues(alpha: opaque ? 1 : .6),
            ),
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
