import 'package:material_ui/material_ui.dart';

import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';

/// Show only the approved origin. Never display query parameters or fragments.
class BrowserToolbar extends StatelessWidget {
  const BrowserToolbar({
    super.key,
    required this.origin,
    required this.close,
    required this.history,
    required this.refresh,
    this.back,
    this.forward,
    this.reload,
    this.loading = false,
    this.title,
  });

  final String origin;
  final String? title;
  final VoidCallback close;
  final VoidCallback? back, forward, reload;
  final bool history, refresh, loading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labels = context.l10n;
    final navigation = MaterialLocalizations.of(context);
    final address = Tooltip(
      message: title ?? origin,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: Space.pill,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.md,
            vertical: Space.sm,
          ),
          child: Text(
            origin,
            textDirection: TextDirection.ltr,
            style: theme.textTheme.bodyMedium,
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
          ),
        ),
      ),
    );
    Widget button(String name, IconData icon, VoidCallback? action) =>
        SizedBox.square(
          dimension: Space.target,
          child: IconButton(tooltip: name, icon: Icon(icon), onPressed: action),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: Space.xs,
        vertical: Space.xs,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final buttons = 1 + (history ? 2 : 0) + (refresh ? 1 : 0);
          final stacked =
              constraints.maxWidth - buttons * Space.target <
              MediaQuery.textScalerOf(context).scale(108);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  button(
                    navigation.closeButtonTooltip,
                    Icons.close_rounded,
                    close,
                  ),
                  if (history) ...[
                    button(
                      navigation.backButtonTooltip,
                      Icons.arrow_back_rounded,
                      back,
                    ),
                    button(
                      labels.bookWebForward,
                      Icons.arrow_forward_rounded,
                      forward,
                    ),
                  ],
                  if (stacked) const Spacer() else Expanded(child: address),
                  if (refresh)
                    button(
                      loading ? labels.stop : labels.safeVerifyReload,
                      loading ? Icons.stop_rounded : Icons.refresh_rounded,
                      reload,
                    ),
                ],
              ),
              if (stacked) address,
            ],
          );
        },
      ),
    );
  }
}
