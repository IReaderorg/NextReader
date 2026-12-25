import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../plugin_scope.dart';

/// Opens an editable provider draft. The picker never saves or activates it.
class PluginPresetPicker extends StatelessWidget {
  const PluginPresetPicker({
    super.key,
    required this.presets,
    required this.onSelected,
    this.selected,
    this.onReset,
  });

  final List<InstalledPlugin> presets;
  final ValueChanged<InstalledPlugin>? onSelected;
  final InstalledPlugin? selected;
  final VoidCallback? onReset;

  Future<void> _pick(BuildContext context) async {
    FocusScope.of(context).unfocus();
    final chosen = await sheet<InstalledPlugin>(
      context,
      ListView.builder(
        shrinkWrap: true,
        itemCount: presets.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return ListTile(
              title: Text(
                context.l10n.pluginPresets,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              trailing: const CloseButton(),
            );
          }
          final item = presets[index - 1];
          return ListTile(
            title: Text(item.name),
            subtitle: Text(
              item.speech?.address ?? item.translation!.endpoint,
              textDirection: TextDirection.ltr,
            ),
            onTap: () => Navigator.pop(context, item),
          );
        },
      ),
    );
    if (chosen == null ||
        !context.mounted ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    // Applying a draft must refer to exactly the version the reader saw.
    final current = PluginScope.enabledOf(context).any(
      (item) =>
          item.id == chosen.id &&
          item.version == chosen.version &&
          item.sha256 == chosen.sha256,
    );
    if (!current) {
      notify(context, context.l10n.pluginStale);
      return;
    }
    onSelected?.call(chosen);
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: Space.sm),
    leading: const Icon(Icons.extension_outlined),
    title: Text(context.l10n.pluginPresets),
    subtitle: selected == null ? null : Text(selected!.name),
    trailing: onReset == null
        ? const Icon(Icons.chevron_right_rounded)
        : IconButton(
            key: const Key('plugin-reset'),
            tooltip: context.l10n.reset,
            icon: const Icon(Icons.undo_rounded),
            onPressed: onReset,
          ),
    enabled: onSelected != null,
    onTap: onSelected == null || presets.isEmpty ? null : () => _pick(context),
  );
}
