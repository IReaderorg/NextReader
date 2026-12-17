import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart';
import 'package:nextreader/design/theme.dart';

import '../../domain/repositories/directory.dart';

enum RepositoryAction { open, edit, toggle, earlier, later, remove }

Future<RepositoryAction?> repositoryActions(
  BuildContext context,
  RepositoryPin pin,
  List<RepositoryPin> pins,
) => sheet<RepositoryAction>(
  context,
  Builder(
    builder: (dialog) {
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
                'Open repository',
              ),
            option(
              RepositoryAction.edit,
              Icons.edit_outlined,
              'Edit repository',
            ),
            if (pin.enabled)
              option(
                RepositoryAction.toggle,
                Icons.pause_circle_outline,
                'Disable repository',
              )
            else
              option(
                RepositoryAction.toggle,
                Icons.play_circle_outline,
                'Enable repository',
              ),
            if (pin != pins.first)
              option(
                RepositoryAction.earlier,
                Icons.arrow_upward_rounded,
                'Move up',
              ),
            if (pin != pins.last)
              option(
                RepositoryAction.later,
                Icons.arrow_downward_rounded,
                'Move down',
              ),
            option(
              RepositoryAction.remove,
              Icons.delete_outline_rounded,
              'Remove repository',
            ),
            const SizedBox(height: Space.sm),
          ],
        ),
      );
    },
  ),
);

Future<bool?> confirmRepositoryRemoval(
  BuildContext context,
  RepositoryPin pin,
) => showDialog<bool>(
  context: context,
  builder: (dialog) => AlertDialog(
    title: const Text('Remove repository?'),
    content: Text(
      'Remove ${pin.name} from the list? Installed sources and saved books will stay on this device.',
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(dialog).pop(false),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(dialog).pop(true),
        child: const Text('Remove'),
      ),
    ],
  ),
);
