import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'shared.dart';

/// Installs external Rust WebAssembly (`.wasm`) sources from a user-provided
/// HTTPS repository `index.json` URL or a local `.wasm` file.
/// Zero hardcoded sources or preset repositories are included.
class AddSourcePage extends StatefulWidget {
  const AddSourcePage({
    super.key,
    this.repository,
    this.initialIndex,
    this.backend,
    this.registry,
    this.pickFile,
  });

  final Uri? repository;
  final WasmRepoIndex? initialIndex;
  final WasmSourceBackend? backend;
  final SourceRegistry? registry;
  final Future<Uint8List?> Function()? pickFile;

  @override
  State<AddSourcePage> createState() => _AddSourcePageState();
}

class _AddSourcePageState extends State<AddSourcePage> {
  final _url = TextEditingController();
  final _originsInput = TextEditingController();
  late final WasmSourceBackend _backend = widget.backend ?? wasmBackend;
  late final SourceRegistry _registry = widget.registry ?? sourceRegistry;

  WasmRepoIndex? _index;
  Uri? _origin;
  LocalWasmPreview? _local;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.repository != null) {
      _url.text = widget.repository.toString();
      _origin = widget.repository;
    }
    if (widget.initialIndex != null) {
      _index = widget.initialIndex;
    }
  }

  @override
  void dispose() {
    _url.dispose();
    _originsInput.dispose();
    super.dispose();
  }

  Future<void> _loadRepository() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _local = null;
    });
    try {
      final uri = sourceUrl(_url.text.trim());
      await _registry.load();
      final idx = await _backend.fetchRepositoryIndex(uri);
      if (!mounted) return;
      setState(() {
        _origin = uri;
        _index = idx;
      });
    } catch (error) {
      if (mounted) setState(() => _error = message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickLocalWasm() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _index = null;
    });
    try {
      final bytes = await (widget.pickFile ?? pickWasmFile)();
      if (bytes == null || !mounted) return;
      final preview = await _backend.inspectLocalWasm(bytes);
      if (!mounted) return;
      _originsInput.text = preview.baseUrls.join('\n');
      setState(() => _local = preview);
    } catch (error) {
      if (mounted) setState(() => _error = message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installEntry(WasmRepoEntry entry) async {
    if (entry.abi != supportedWasmAbi) {
      setState(
        () => _error =
            '${entry.name} requires ABI ${entry.abi} (this app supports ABI $supportedWasmAbi).',
      );
      return;
    }
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Install ${entry.name}?'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Version ${entry.version} · ${entry.language} · ABI ${entry.abi}',
              ),
              const SizedBox(height: Space.sm),
              const Text('Approved website origins:'),
              Text(entry.origins.join('\n')),
              if (entry.coverOrigins.isNotEmpty) ...[
                const SizedBox(height: Space.sm),
                const Text('Approved cover CDN origins:'),
                Text(entry.coverOrigins.join('\n')),
              ],
              const SizedBox(height: Space.sm),
              Text('SHA-256: ${entry.sha256}'),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Approve & install'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _backend.installFromRepo(
        entry,
        approvedOrigins: entry.origins,
        coverOrigins: entry.coverOrigins,
        repository: _origin,
      );
      if (_origin != null) {
        await rememberSourceRepository(_origin!, name: _index?.name);
      }
      await _registry.reload();
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) setState(() => _error = message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installLocal(LocalWasmPreview preview) async {
    final origins = _originsInput.text
        .split(RegExp(r'[\r\n,]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (origins.isEmpty) {
      setState(() => _error = 'Enter at least one HTTPS origin to approve.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _backend.installLocalWasm(
        Uint8List.fromList(preview.bytes),
        approvedOrigins: origins,
        coverOrigins: const [],
      );
      await _registry.reload();
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) setState(() => _error = message(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      StreamBuilder<void>(stream: _registry.changes, builder: _content);

  Widget _content(BuildContext context, AsyncSnapshot<void> _) {
    final theme = Theme.of(context);
    final index = _index;
    final visible = index == null
        ? const <WasmRepoEntry>[]
        : _registry.visibleEntries(index.sources);
    final hiddenAdult = index == null
        ? 0
        : index.sources.length - visible.length;

    return Scaffold(
      appBar: AppBar(title: const Text('Add external source')),
      body: SourceBody(
        child: ListView(
          padding: Space.sheet,
          children: [
            Text(
              'NextReader ships with no built-in sources. Enter an external HTTPS repository URL (index.json) or select a compiled Rust .wasm source file.',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Space.md),
            TextField(
              controller: _url,
              enabled: !_busy,
              textDirection: TextDirection.ltr,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Repository HTTPS URL (index.json)',
                hintText: 'https://example.org/sources/index.json',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _loadRepository(),
            ),
            const SizedBox(height: Space.sm),
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              children: [
                FilledButton.icon(
                  onPressed: _busy ? null : _loadRepository,
                  icon: const Icon(Icons.cloud_download_outlined),
                  label: const Text('Review repository'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _pickLocalWasm,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: const Text('Install local .wasm'),
                ),
                if (_registry.showAdult) const AdultAccessButton(),
              ],
            ),
            if (_busy) ...[
              const SizedBox(height: Space.md),
              const LinearProgressIndicator(),
            ],
            if (_error != null) ...[
              const SizedBox(height: Space.md),
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
            if (_local case final preview?) ...[
              const SizedBox(height: Space.lg),
              Card(
                child: Padding(
                  padding: Space.sheet,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(preview.name, style: theme.textTheme.titleMedium),
                      Text(
                        '${preview.id} · ${preview.language} · v${preview.version}',
                      ),
                      if (preview.description.isNotEmpty) ...[
                        const SizedBox(height: Space.xs),
                        Text(preview.description),
                      ],
                      const SizedBox(height: Space.sm),
                      Text(
                        'SHA-256: ${preview.sha256}',
                        style: theme.textTheme.bodySmall,
                      ),
                      const SizedBox(height: Space.md),
                      TextField(
                        controller: _originsInput,
                        enabled: !_busy,
                        textDirection: TextDirection.ltr,
                        minLines: 1,
                        maxLines: 4,
                        decoration: const InputDecoration(
                          labelText: 'Approved HTTPS origins (one per line)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: Space.md),
                      FilledButton.icon(
                        onPressed: _busy ? null : () => _installLocal(preview),
                        icon: const Icon(Icons.verified_user_outlined),
                        label: const Text('Approve & install .wasm'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (index != null) ...[
              const SizedBox(height: Space.lg),
              Text(
                index.name.isEmpty
                    ? 'Available sources (${visible.length})'
                    : '${index.name} (${visible.length})',
                style: theme.textTheme.titleMedium,
              ),
              if (hiddenAdult > 0)
                Padding(
                  padding: const EdgeInsets.only(top: Space.xs),
                  child: Text(
                    '$hiddenAdult 18+ ${hiddenAdult == 1 ? 'source is' : 'sources are'} hidden in Security & privacy.',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              const SizedBox(height: Space.sm),
              for (final entry in visible)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(entry.name),
                  subtitle: Text(
                    '${entry.origins.join(', ')} · ${entry.language} · v${entry.version}${entry.adult ? ' · 18+' : ''}',
                  ),
                  trailing: FilledButton.tonal(
                    onPressed: _busy ? null : () => _installEntry(entry),
                    child: Text(
                      _registry.find(entry.id) == null ? 'Install' : 'Update',
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
