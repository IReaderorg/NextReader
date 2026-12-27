import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/motion.dart';
import 'package:nextreader/design/theme.dart';

/// Back stays outside the scrollable retry or cancellation panel. Let the
/// route handle it so keyboard, system and touch exits save the same position.
class ReaderLoadView extends StatelessWidget {
  const ReaderLoadView({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(padding: EdgeInsets.all(Space.xs), child: BackButton()),
        Expanded(
          child:
              child ??
              Semantics(
                liveRegion: true,
                child: const Center(child: LoadingSpinner()),
              ),
        ),
      ],
    ),
  );
}
