import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import '../domain/registry.dart';
import 'shared.dart';

class SourceVisibilityTile extends StatelessWidget {
  const SourceVisibilityTile({super.key, required this.registry});
  final SourceRegistry registry;

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: registry.load(),
    builder: (context, snapshot) => StreamBuilder<void>(
      stream: registry.changes,
      builder: (context, _) => SwitchListTile.adaptive(
        title: Text(context.l10n.showNsfwContent),
        subtitle: Text(
          snapshot.hasError
              ? sourceMessage(context.l10n, snapshot.error)
              : context.l10n.displayAdultContentInSearchResults,
        ),
        value: registry.showAdult,
        onChanged:
            snapshot.hasError ||
                snapshot.connectionState != ConnectionState.done
            ? null
            : (show) async {
                try {
                  await registry.setShowAdult(show);
                } catch (error) {
                  if (context.mounted) {
                    notify(context, sourceMessage(context.l10n, error));
                  }
                }
              },
      ),
    ),
  );
}
