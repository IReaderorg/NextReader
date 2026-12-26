import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';

import '../../../../l10n/app_strings.dart';
import '../../../plugins/plugin_scope.dart';
import '../../domain/repositories/directory.dart';

enum RepositoryAction {
  open,
  policy,
  plugins,
  edit,
  toggle,
  earlier,
  later,
  remove,
}

Future<RepositoryAction?> repositoryActions(
  BuildContext context,
  RepositoryPin pin,
  List<RepositoryPin> pins, {
  bool policies = false,
}) => sheet<RepositoryAction>(
  context,
  Builder(
    builder: (dialog) {
      final s = dialog.l10n;
      Widget option(RepositoryAction action, IconData icon, String label) =>
          ActionTile(
            icon: icon,
            title: label,
            onTap: () => Navigator.of(dialog).pop(action),
          );
      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: Space.sheet,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(pin.name, style: Theme.of(dialog).textTheme.titleLarge),
                  const SizedBox(height: Space.xs),
                  SelectableText(
                    pin.url.toString(),
                    textDirection: TextDirection.ltr,
                  ),
                ],
              ),
            ),
            if (pin.enabled)
              option(
                RepositoryAction.open,
                Icons.extension_outlined,
                s.repositoryOpen,
              ),
            if (policies && !pin.url.hasQuery)
              option(
                RepositoryAction.policy,
                Icons.verified_user_outlined,
                s.repoReleasePolicy,
              ),
            if (pin.enabled &&
                !pin.url.hasQuery &&
                PluginScope.controllerOf(dialog) != null)
              option(
                RepositoryAction.plugins,
                Icons.extension_rounded,
                s.pluginBrowsePlugins,
              ),
            option(
              RepositoryAction.edit,
              Icons.edit_outlined,
              s.repositoryEdit,
            ),
            if (pin.enabled)
              option(
                RepositoryAction.toggle,
                Icons.pause_circle_outline,
                s.repositoryDisable,
              )
            else
              option(
                RepositoryAction.toggle,
                Icons.play_circle_outline,
                s.repositoryEnable,
              ),
            if (pin != pins.first)
              option(
                RepositoryAction.earlier,
                Icons.arrow_upward_rounded,
                s.readingRuleMoveUp,
              ),
            if (pin != pins.last)
              option(
                RepositoryAction.later,
                Icons.arrow_downward_rounded,
                s.readingRuleMoveDown,
              ),
            option(
              RepositoryAction.remove,
              Icons.delete_outline_rounded,
              s.repositoryRemove,
            ),
            const SizedBox(height: Space.sm),
          ],
        ),
      );
    },
  ),
);

Future<bool> confirmRepositoryRemoval(BuildContext context, RepositoryPin pin) {
  final s = context.l10n;
  return confirmReaderAction(
    context,
    s.repositoryRemoveTitle,
    s.repositoryRemoveDetail(pin.name),
  );
}
