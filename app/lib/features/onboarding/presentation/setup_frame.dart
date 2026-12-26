import 'package:material_ui/material_ui.dart';

import '../../../design/motion.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../domain/onboarding.dart';

/// All setup steps share spacing, page indicators and actions. The footer
/// stays near the bottom on tall screens and scrolls with enlarged content.
class SetupFrame extends StatelessWidget {
  const SetupFrame({
    super.key,
    required this.step,
    required this.title,
    required this.subtitle,
    required this.symbol,
    required this.actions,
    this.content,
    this.error,
    this.busy = false,
  });
  final SetupStep step;
  final String title;
  final String subtitle;
  final Widget symbol;
  final List<Widget> actions;
  final Widget? content;
  final String? error;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final welcome = step == SetupStep.welcome;
    final size = MediaQuery.sizeOf(context);
    final compact =
        size.width < 360 ||
        size.height - MediaQuery.viewInsetsOf(context).bottom < Space.tablet ||
        MediaQuery.textScalerOf(context).scale(16) > 22;
    final gap = compact ? Space.lg : Space.xl;
    return Scaffold(
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: LayoutBuilder(
              builder: (context, box) => SingleChildScrollView(
                key: ValueKey(step),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: box.maxHeight),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(gap, Space.lg, gap, gap),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _Progress(step),
                        Padding(
                          padding: EdgeInsets.symmetric(vertical: gap),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Center(
                                child: ExcludeSemantics(
                                  child: compact
                                      ? SizedBox.square(
                                          dimension: 64,
                                          child: FittedBox(child: symbol),
                                        )
                                      : symbol,
                                ),
                              ),
                              SizedBox(
                                height: welcome && !compact
                                    ? Space.section
                                    : gap,
                              ),
                              Semantics(
                                header: true,
                                liveRegion: true,
                                child: Text(
                                  title,
                                  style:
                                      (compact
                                              ? theme.textTheme.headlineSmall
                                              : welcome
                                              ? theme.textTheme.headlineLarge
                                              : theme.textTheme.headlineMedium)
                                          ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                          ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                              Text(
                                subtitle,
                                textAlign: TextAlign.center,
                                style: theme.textTheme.bodyLarge?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              if (content != null) ...[
                                SizedBox(
                                  height: compact ? Space.lg : Space.section,
                                ),
                                content!,
                              ],
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (busy) ...[
                              const LoadingBar(),
                              const SizedBox(height: Space.md),
                            ],
                            if (error != null) ...[
                              Semantics(
                                liveRegion: true,
                                child: Text(
                                  error!,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.error,
                                  ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              const SizedBox(height: Space.md),
                            ],
                            for (final (index, action) in actions.indexed) ...[
                              if (index > 0) const SizedBox(height: Space.sm),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: index == 0 ? 56 : Space.target,
                                ),
                                child: action,
                              ),
                            ],
                          ],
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

class _Progress extends StatelessWidget {
  const _Progress(this.step);
  final SetupStep step;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final strings = context.l10n;
    final transition = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : kThemeAnimationDuration;
    return Semantics(
      label: strings.setupPosition(step.index + 1, SetupStep.values.length),
      child: Row(
        children: [
          for (final page in SetupStep.values) ...[
            if (page.index > 0) const SizedBox(width: Space.sm),
            AnimatedContainer(
              duration: transition,
              width: page == step ? Space.section : Space.md,
              height: Space.xs,
              decoration: BoxDecoration(
                borderRadius: Space.pill,
                color: page.index <= step.index
                    ? colors.primary
                    : colors.surfaceContainerHighest,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
