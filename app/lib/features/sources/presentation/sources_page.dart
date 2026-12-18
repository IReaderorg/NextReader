import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';
import 'package:nextreader/design/controls.dart' hide notify;

import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../repositories.dart';
import '../user_sources.dart';
import '../../../l10n/app_strings.dart';
import 'script_review.dart';
import '../domain/source.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'browse_page.dart';
import 'shared.dart';

class SourcesPage extends StatefulWidget {
  const SourcesPage({super.key, required this.discover, required this.onSave});
  final bool discover;
  final SaveSelection onSave;

  @override
  State<SourcesPage> createState() => _SourcesPageState();
}

class _SourcesPageState extends State<SourcesPage> {
  late Future<void> _loading = sourceRegistry.load();

  Future<void> _install([Uri? repository]) async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => AddSourcePage(repository: repository)),
    );
    if (mounted && ok == true) notify(context, 'Sources installed');
  }

  void _open(List<Source> sources) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => BrowsePage(sources: sources, onSave: widget.onSave),
      ),
    );
  }

  Future<void> _apply(Future<void> change) async {
    try {
      await change;
    } catch (error) {
      if (mounted) notify(context, message(error));
    }
  }

  Future<void> _manage(InstalledSource item) async {
    final source = item.source;
    final action = await sheet<String>(
      context,
      sourceAccess(
        sourceRegistry,
        source.edition,
        (dialog) => SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                title: Text(source.name),
                subtitle: Text(
                  '${source.base.host} · ${source.language} · v${source.versionLabel}',
                ),
              ),
              if (item.enabled)
                ActionTile(
                  icon: Icons.explore_outlined,
                  title: 'Browse',
                  onTap: () => Navigator.pop(dialog, 'browse'),
                ),
              if (source.script != null)
                ActionTile(
                  icon: Icons.lock_outline_rounded,
                  title: 'Website access',
                  subtitle: source.script!.origins.join('\n'),
                  onTap: () => Navigator.pop(dialog, 'access'),
                ),
              if (item.repository != null)
                ActionTile(
                  icon: Icons.sync_rounded,
                  title: 'Check for updates',
                  subtitle: item.repository!.host,
                  onTap: () => Navigator.pop(dialog, 'refresh'),
                ),
              ActionTile(
                icon: Icons.delete_outline_rounded,
                title: 'Remove source',
                subtitle: 'Saved books stay in your library.',
                onTap: () => Navigator.pop(dialog, 'remove'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'access') {
      final ok = await reviewExtension(
        context,
        listing: source.edition!,
        repository: item.repository,
        installer: scriptInstaller,
        permissionsOnly: true,
      );
      if (mounted && ok) notify(context, 'Website access updated.');
      return;
    }
    if (action == 'browse') _open([source]);
    if (action == 'refresh') return _install(item.repository);
    if (action == 'remove') {
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('Remove ${source.name}?'),
          content: const Text('Your offline books will stay in your library.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Remove'),
            ),
          ],
        ),
      );
      if (accepted == true) await _apply(scriptInstaller.uninstall(source.id));
    }
  }

  @override
  Widget build(BuildContext context) => SourceBody(
    child: FutureBuilder<void>(
      future: _loading,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return SourceMessage(
            message(snapshot.error),
            retry: () => setState(() {
              _loading = sourceRegistry.load();
            }),
          );
        }
        if (snapshot.connectionState != ConnectionState.done) {
          return const LinearProgressIndicator();
        }
        return StreamBuilder<void>(
          stream: sourceRegistry.changes,
          builder: (context, _) => _content(context),
        );
      },
    ),
  );

  Widget _content(BuildContext context) {
    final theme = Theme.of(context);
    final discover = widget.discover;
    final entries = sourceRegistry.entries
        .where((item) => !discover || item.enabled)
        .toList();
    final searchable = [
      for (final e in entries)
        if (e.source.canSearch) e.source,
    ];
    final addSource = FilledButton.icon(
      onPressed: () => _install(),
      icon: const Icon(Icons.add_rounded),
      label: const Text('Add source'),
    );
    final add = Wrap(
      spacing: Space.sm,
      runSpacing: Space.sm,
      alignment: WrapAlignment.center,
      children: [
        addSource,
        if (sourceRegistry.showAdult) const AdultAccessButton(),
        if (!discover)
          OutlinedButton.icon(
            icon: const Icon(Icons.code),
            label: Text(context.l10n.userSources),
            onPressed: () => showUserSources(context),
          ),
        if (!discover)
          OutlinedButton.icon(
            icon: const Icon(Icons.dns_outlined),
            label: const Text('Repositories'),
            onPressed: () => showRepositories(context),
          ),
      ],
    );
    if (entries.isEmpty) {
      final disabled = discover && sourceRegistry.entries.isNotEmpty;
      return EmptyPanel(
        title: disabled
            ? 'Sources are paused'
            : discover
            ? 'Find your next book'
            : 'Add your first source',
        message: disabled ? 'Enable a source in Sources to browse its books.' : 'Choose a repository or add JSON rules to browse online and save chapters offline.',
        action: add,
        icon: discover ? Icons.explore_outlined : Icons.extension_outlined,
      );
    }
    return ListView.builder(
      padding: Space.sheet,
      itemCount: entries.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: discover
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (sourceRegistry.showAdult) const AdultAccessButton(),
                      searchable.length > 1
                          ? OutlinedButton.icon(
                              onPressed: () => _open(searchable),
                              icon: const Icon(Icons.search),
                              label: const Text('Search all sources'),
                            )
                          : Text(
                              'Browse by source',
                              style: theme.textTheme.titleMedium,
                            ),
                    ],
                  )
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: add,
                  ),
          );
        }
        final item = entries[index - 1];
        final source = item.source;
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(source.name),
          subtitle: Text(sourceSubtitle(source)),
          leading: Icon(
            discover ? Icons.public_rounded : Icons.extension_outlined,
            color: theme.colorScheme.primary,
          ),
          trailing: discover
              ? const Icon(Icons.chevron_right_rounded)
              : Switch(
                  value: item.enabled,
                  onChanged: (value) =>
                      _apply(sourceRegistry.enable(source.id, value)),
                ),
          onTap: () => discover ? _open([source]) : _manage(item),
        );
      },
    );
  }
}
