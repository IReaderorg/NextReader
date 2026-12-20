import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_strings.dart';
import 'theme.dart';

final class CommandAction {
  const CommandAction({
    required this.title,
    this.subtitle = '',
    required this.icon,
    this.shortcut,
    this.category = '',
    required this.onSelected,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final String? shortcut;
  final String category;
  final VoidCallback onSelected;

  String _group(AppStrings labels) =>
      category.isEmpty ? labels.commandActions : category;
}

Future<void> showCommandPalette(
  BuildContext context, {
  required List<CommandAction> actions,
}) async {
  final chosen = await showDialog<CommandAction>(
    context: context,
    builder: (_) => CommandPaletteDialog(actions: actions),
  );
  if (chosen == null) return;
  await Future<void>.delayed(Duration.zero);
  chosen.onSelected();
}

Future<void> showKeyboardShortcutsDialog(BuildContext context) =>
    showDialog<void>(
      context: context,
      builder: (dialog) {
        final labels = dialog.l10n;
        return AlertDialog(
          title: Text(labels.appHomeShortcuts),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _ShortcutRow(labels.appHomeCtrl('K'), labels.shortcutPalette),
                _ShortcutRow(labels.appHomeCtrl('/'), labels.shortcutKeyboard),
                _ShortcutRow(labels.appHomeCtrl('1..5'), labels.shortcutTabs),
                _ShortcutRow(
                  labels.shortcutSelectionKeys,
                  labels.shortcutSelection,
                ),
                const Divider(height: 20),
                _ShortcutRow(
                  labels.shortcutForwardKeys,
                  labels.shortcutForward,
                ),
                _ShortcutRow(labels.shortcutBackKeys, labels.shortcutBackward),
                _ShortcutRow(labels.shortcutChapterKeys, labels.shortcutPage),
                _ShortcutRow(
                  labels.appHomeCtrl(labels.shortcutChapterKeys),
                  labels.shortcutChapter,
                ),
                _ShortcutRow(labels.shortcutJumpKeys, labels.shortcutJump),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(labels.close),
            ),
          ],
        );
      },
    );

class _ShortcutRow extends StatelessWidget {
  const _ShortcutRow(this.keys, this.description);
  final String keys;
  final String description;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Space.md,
        runSpacing: Space.xs,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(
                keys,
                textDirection: TextDirection.ltr,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Text(description, style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }
}

class CommandPaletteDialog extends StatefulWidget {
  const CommandPaletteDialog({super.key, required this.actions});
  final List<CommandAction> actions;

  @override
  State<CommandPaletteDialog> createState() => _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends State<CommandPaletteDialog> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _pick(CommandAction item) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(item);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final labels = context.l10n;
    final stacked =
        MediaQuery.sizeOf(context).width < 400 ||
        MediaQuery.textScalerOf(context).scale(12) > 18;
    final query = _query.text.trim();
    final term = query.toLowerCase();
    final filtered = [
      for (final action in widget.actions)
        if (term.isEmpty ||
            action.title.toLowerCase().contains(term) ||
            action.subtitle.toLowerCase().contains(term) ||
            action._group(labels).toLowerCase().contains(term))
          action,
    ];
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (filtered.isNotEmpty) _pick(filtered.first);
        },
      },
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540, maxHeight: 520),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: _query,
                  autofocus: true,
                  textInputAction: TextInputAction.go,
                  decoration: InputDecoration(
                    prefixIcon: const Icon(Icons.search_rounded),
                    hintText: labels.commandHint,
                    suffixIcon: term.isEmpty
                        ? null
                        : IconButton(
                            tooltip: labels.clear,
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () {
                              _query.clear();
                              setState(() {});
                            },
                          ),
                  ),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) {
                    if (filtered.isNotEmpty) _pick(filtered.first);
                  },
                ),
                const SizedBox(height: Space.sm),
                Flexible(
                  child: filtered.isEmpty
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              labels.commandEmpty(query),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final item = filtered[index];
                            final trailing = item.shortcut != null
                                ? DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: colors.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      child: Text(
                                        item.shortcut!,
                                        textDirection: TextDirection.ltr,
                                        style: theme.textTheme.labelSmall,
                                      ),
                                    ),
                                  )
                                : Text(
                                    item._group(labels),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  );
                            return ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              leading: Icon(item.icon, size: 20),
                              title: Text(
                                item.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: item.subtitle.isEmpty && !stacked
                                  ? null
                                  : Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        if (item.subtitle.isNotEmpty)
                                          Text(
                                            item.subtitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        if (stacked) trailing,
                                      ],
                                    ),
                              trailing: stacked
                                  ? null
                                  : ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 132,
                                      ),
                                      child: trailing,
                                    ),
                              onTap: () => _pick(item),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
