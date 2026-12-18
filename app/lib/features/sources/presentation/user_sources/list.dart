import 'package:material_ui/material_ui.dart';

import '../../../../design/controls.dart';
import '../../../../design/reader_tabs.dart';
import '../../../../design/theme.dart';
import '../../../../l10n/app_strings.dart';
import '../../domain/author_sources.dart';
import '../../domain/registry.dart';
import '../../domain/source.dart';
import '../../domain/user_source.dart';
import '../../domain/source_templates.dart';
import '../../source_services.dart' show pickSource;
import '../shared.dart' show message, SourceMessage, SourceBody;

part 'documents.dart';
part 'fields.dart';
part 'editor.dart';

class UserSourcesPage extends StatelessWidget {
  const UserSourcesPage({super.key, required this.editor});
  final AuthorSources editor;

  Future<void> _create(
    BuildContext context, {
    RuleDraft? draft,
    bool wizard = false,
  }) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => _SourceEditor(
        editor: editor,
        initial: draft ?? editor.open(),
        wizard: wizard,
      ),
    ),
  );

  Future<void> _import(BuildContext context) async {
    final draft = await _importRules(context, editor);
    if (context.mounted && draft != null) await _create(context, draft: draft);
  }

  Future<void> _remove(
    BuildContext context,
    List<InstalledSource> selected, {
    bool all = false,
  }) async {
    final l = context.l10n;
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(all ? l.deleteAllSources : l.deleteSource),
        content: Text(
          all
              ? 'Remove all ${selected.length} local sources? Your saved books will stay in the library.'
              : 'Remove ${selected.single.source.name}? Your saved books will stay in the library.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l.delete),
          ),
        ],
      ),
    );
    if (yes == true && context.mounted) {
      await _apply(context, editor.registry.removeUserSources(selected));
    }
  }

  Future<void> _apply(BuildContext context, Future<void> change) async {
    try {
      await change;
    } catch (error) {
      if (context.mounted) notify(context, message(error));
    }
  }

  void _share(BuildContext context, [InstalledSource? entry]) {
    try {
      if (entry == null) {
        _shareRules(context, editor.exportAll());
        return;
      }
      final draft = editor.open(entry);
      _shareRules(
        context,
        editor.export(draft),
        link: editor.export(draft, link: true),
      );
    } catch (error) {
      notify(context, message(error));
    }
  }

  void _help(BuildContext context) {
    final l = context.l10n;
    showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(l.userSources),
        content: const Text(
          'Use a public HTTPS website you trust. Enter a search URL with {{key}} or an explore URL. Add {{page}} for pagination.\n\nUse CSS selectors such as article, h2, a@href and img@src. Choose self for a link on the matched item. Set the chapter list, chapter name, chapter link and main text selector.\n\nImport one IReader JSON definition or source link here. Use Add source for a repository or a list. Avoid including private tokens.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: Text(l.close),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: editor.registry.load(),
    builder: (context, status) => StreamBuilder<void>(
      stream: editor.registry.changes,
      builder: (context, _) => _body(context, status),
    ),
  );

  Widget _body(BuildContext context, AsyncSnapshot<void> status) {
    final l = context.l10n;
    final entries = editor.registry.userSources;
    final ready =
        status.connectionState == ConnectionState.done && !status.hasError;
    return Scaffold(
      appBar: AppBar(
        title: Text(l.userSources),
        actions: [
          IconButton(
            tooltip: l.help,
            onPressed: () => _help(context),
            icon: const Icon(Icons.help_outline),
          ),
          IconButton(
            tooltip: l.importAction,
            onPressed: ready ? () => _import(context) : null,
            icon: const Icon(Icons.file_download_outlined),
          ),
          if (entries.isNotEmpty) ...[
            IconButton(
              tooltip: l.exportAll,
              onPressed: () => _share(context),
              icon: const Icon(Icons.file_upload_outlined),
            ),
            IconButton(
              tooltip: l.deleteAllSources,
              onPressed: () => _remove(context, entries, all: true),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
          ],
        ],
      ),
      floatingActionButton: entries.isEmpty
          ? null
          : FloatingActionButton(
              tooltip: l.createSource,
              onPressed: () => _options(context),
              child: const Icon(Icons.add),
            ),
      body: SourceBody(
        child: status.hasError
            ? SourceMessage(message(status.error))
            : !ready
            ? const LinearProgressIndicator()
            : entries.isEmpty
            ? EmptyPanel(
                icon: Icons.code_outlined,
                title: l.noUserSources,
                message: l.userSourcesHint,
                action: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton.icon(
                      onPressed: () => _create(context, wizard: true),
                      icon: const Icon(Icons.auto_awesome_outlined),
                      label: Text(
                        l.createWithWizard,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    Wrap(
                      alignment: WrapAlignment.center,
                      children: [
                        TextButton.icon(
                          onPressed: () => _import(context),
                          icon: const Icon(Icons.file_download_outlined),
                          label: Text(l.importAction),
                        ),
                        TextButton.icon(
                          onPressed: () => _create(context),
                          icon: const Icon(Icons.code_outlined),
                          label: Text(l.advanced),
                        ),
                      ],
                    ),
                    TextButton(
                      onPressed: () => _help(context),
                      child: Text(l.learnHowToCreateSources),
                    ),
                  ],
                ),
              )
            : ListView.builder(
                itemCount: entries.length,
                padding: const EdgeInsets.only(bottom: 100),
                itemBuilder: (context, i) => _row(context, entries[i]),
              ),
      ),
    );
  }

  Future<void> _options(BuildContext context) async {
    final l = context.l10n;
    final result = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ActionTile(
              icon: Icons.auto_awesome_outlined,
              title: l.wizard,
              onTap: () => Navigator.pop(sheet, 0),
            ),
            ActionTile(
              icon: Icons.code,
              title: l.advanced,
              onTap: () => Navigator.pop(sheet, 1),
            ),
            ActionTile(
              icon: Icons.file_download_outlined,
              title: l.importAction,
              onTap: () => Navigator.pop(sheet, 2),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted || result == null) return;
    if (result == 2) {
      await _import(context);
    } else {
      await _create(context, wizard: result == 0);
    }
  }

  Widget _row(BuildContext context, InstalledSource entry) {
    final l = context.l10n;
    final source = entry.source as UserSource;
    return Column(
      children: [
        ListTile(
          title: Text(source.name),
          subtitle: Text(
            [source.base.host, source.language, ?source.group].join(' · '),
          ),
          trailing: Switch.adaptive(
            value: entry.enabled,
            onChanged: (value) =>
                _apply(context, editor.registry.enable(source.id, value)),
          ),
          onTap: () => _create(context, draft: editor.open(entry)),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: l.edit,
              onPressed: () => _create(context, draft: editor.open(entry)),
            ),
            IconButton(
              icon: const Icon(Icons.share_outlined),
              tooltip: l.share,
              onPressed: () => _share(context, entry),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: l.deleteSource,
              onPressed: () => _remove(context, [entry]),
            ),
            const SizedBox(width: Space.sm),
          ],
        ),
        const Divider(height: 1),
      ],
    );
  }
}
