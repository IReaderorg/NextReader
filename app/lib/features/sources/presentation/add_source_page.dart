import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../../security/presentation/security_controls.dart';
import '../domain/source.dart';
import '../domain/install_script.dart';
import 'script_review.dart';
import '../source_services.dart';
import 'extension_inventory.dart';
import 'shared.dart';

class AddSourcePage extends StatefulWidget {
  const AddSourcePage({
    super.key,
    this.repository,
    this.initialPreview,
    this.scriptInstaller,
  });
  final InstallScript? scriptInstaller;
  final Preview? initialPreview;
  final Uri? repository;
  @override
  State<AddSourcePage> createState() => _AddSourcePageState();
}

class _AddSourcePageState extends State<AddSourcePage> {
  final _input = TextEditingController();
  late final installer = widget.scriptInstaller ?? scriptInstaller;
  late final Future<bool> scriptSupport = installer.available().catchError(
    (Object _) => false,
  );
  Preview? _preview;
  final _selection = <String>{};
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _input.text = widget.repository?.toString() ?? '';
    final initial = widget.initialPreview;
    if (initial != null &&
        widget.repository != null &&
        initial.origin == widget.repository) {
      _select(initial);
    }
  }

  void _select(Preview result) {
    final visible = installer.registry.visible(result.batch);
    _preview = result;
    _selection.clear();
    if (visible.sources.length == 1) {
      _selection.add(visible.sources.single.id);
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _review({bool file = false}) async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final text = file ? await pickSource() : _input.text;
      if (text == null || !mounted) return;
      await installer.registry.load();
      final result = await previewSource(text);
      if (!mounted) return;
      _select(result);
    } catch (error) {
      _error = message(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _script(ExtensionListing entry) async {
    final ok = await reviewExtension(
      context,
      listing: entry,
      repository: _preview?.origin,
      installer: installer,
    );
    if (mounted && ok) Navigator.pop(context, true);
  }

  Future<void> _install(Preview preview) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final selection = preview.batch.sources
          .where((s) => _selection.contains(s.id))
          .toList();
      await installer.registry.install(selection, preview.origin);
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = message(error);
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: installer.registry.changes,
    builder: _content,
  );

  Widget _content(BuildContext context, AsyncSnapshot<void> _) {
    final input = _preview;
    final Preview? preview = input == null
        ? null
        : (
            batch: installer.registry.visible(input.batch),
            origin: input.origin,
          );
    final hidden =
        input != null &&
        preview != null &&
        (preview.batch.sources.length < input.batch.sources.length ||
            preview.batch.extensions.length < input.batch.extensions.length);
    final canInstall =
        preview?.batch.sources.any((s) => _selection.contains(s.id)) ?? false;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(preview == null ? 'Add source' : 'Review sources'),
      ),
      body: SourceBody(
        child: CustomScrollView(
          key: ValueKey(preview != null),
          slivers: [
            SliverPadding(
              padding: Space.sheet,
              sliver: SliverList.list(
                children: [
                  if (preview == null) ...[
                    Text(
                      'Choose a repository or paste a link or JSON.',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: Space.sm),
                    Wrap(
                      spacing: Space.sm,
                      children: [
                        for (final repo in repositoryPresets.entries)
                          ActionChip(
                            label: Text(repo.key),
                            onPressed: _busy
                                ? null
                                : () {
                                    _input.text = repo.value;
                                    setState(() => _error = null);
                                  },
                          ),
                      ],
                    ),
                    const SizedBox(height: Space.lg),
                    TextField(
                      controller: _input,
                      minLines: 2,
                      maxLines: 5,
                      autocorrect: false,
                      enableSuggestions: false,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        labelText: 'HTTPS address or JSON',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 18),
                    FilledButton(
                      onPressed: _busy ? null : () => _review(),
                      child: const Text('Review'),
                    ),
                    const SizedBox(height: Space.sm),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : () => _review(file: true),
                      icon: const Icon(Icons.file_open_outlined),
                      label: const Text('Open JSON file'),
                    ),
                    const SizedBox(height: Space.page),
                    Text(
                      'Review the index before installing. Supported IReader editions and JSON rules are ready to use. JavaScript extensions require a separate review on Android or Windows.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ] else ...[
                    Text(
                      preview.origin?.host ?? 'Local JSON',
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: Space.sm),
                    if (hidden && installer.registry.showAdult)
                      const AdultAccessButton(),
                    if (hidden)
                      const Text(
                        '18+ sources are hidden. You can change this in Security & Privacy.',
                      ),
                    if (preview.batch.sources.any((s) => s.edition != null))
                      const Text(
                        'Supported IReader sources use built-in reading rules. No APK or JAR is downloaded. Sites receive requests when you browse.',
                      ),
                    if (preview.batch.sources.any((s) => s.edition == null))
                      const Text(
                        'Only install trusted sources. Sites receive your requests and search terms when you use them.',
                      ),
                    if (preview.batch.rejected > 0)
                      Text(
                        '${preview.batch.rejected} unsupported or duplicate entries skipped.',
                      ),
                    const SizedBox(height: Space.md),
                    if (preview.batch.sources.isNotEmpty) ...[
                      for (final source in preview.batch.sources)
                        _choice(source),
                      const SizedBox(height: Space.lg),
                      FilledButton(
                        onPressed: !canInstall || _busy
                            ? null
                            : () => _install(preview),
                        child: const Text('Install'),
                      ),
                    ],
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(() {
                              _preview = null;
                              _error = null;
                            }),
                      child: const Text('Change source'),
                    ),
                  ],
                  if (_busy) const LinearProgressIndicator(),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
            if (preview != null && preview.batch.extensions.isNotEmpty)
              FutureBuilder<bool>(
                future: scriptSupport,
                builder: (_, snapshot) => ExtensionInventory(
                  entries: preview.batch.extensions,
                  repository: preview.origin,
                  review: snapshot.data == true ? _script : null,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _choice(Source source) {
    final old = installer.registry.find(source.id);
    final action = old == null
        ? ''
        : old.source.version < source.version
        ? ' · Update'
        : ' · Reinstall';
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      value: _selection.contains(source.id),
      title: Text(source.name),
      subtitle: Text('${sourceSubtitle(source)}$action'),
      onChanged: _busy
          ? null
          : (value) => setState(() {
              if (value == true) {
                _selection.add(source.id);
              } else {
                _selection.remove(source.id);
              }
            }),
    );
  }
}
