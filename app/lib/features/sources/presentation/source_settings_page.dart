import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' hide notify;
import 'package:nextreader/design/navigation.dart';
import 'package:nextreader/design/theme.dart';

import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../source_services.dart';
import 'shared.dart';

/// Per-source settings editor backed by `wasm_source_get_settings` and
/// `wasm_source_set_setting` in the Rust WASM source host.
class SourceSettingsPage extends StatefulWidget {
  const SourceSettingsPage({super.key, required this.source, this.backend});

  final Source source;
  final WasmSourceBackend? backend;

  @override
  State<SourceSettingsPage> createState() => _SourceSettingsPageState();
}

class _SourceSettingsPageState extends State<SourceSettingsPage> {
  WasmSourceBackend get _backend => widget.backend ?? wasmBackend;
  late Future<List<SourceSetting>> _entries = _backend.getSettings(
    widget.source.id,
  );
  bool _saving = false;

  void _reload() {
    setState(() {
      _entries = _backend.getSettings(widget.source.id);
    });
  }

  Future<void> _edit({SourceSetting? existing}) async {
    final result = await showDialog<SourceSetting>(
      context: context,
      builder: (_) => _SettingDialog(existing: existing),
    );
    if (result == null || !mounted) return;
    setState(() => _saving = true);
    try {
      await _backend.setSetting(widget.source.id, result.key, result.value);
      if (!mounted) return;
      notify(context, 'Saved setting "${result.key}"');
      _reload();
    } catch (err) {
      if (mounted) notify(context, message(err));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final source = widget.source;
    final digest = source.sha256.length >= 16
        ? '${source.sha256.substring(0, 16)}…'
        : source.sha256;
    return Scaffold(
      appBar: AppBar(
        title: Text('${source.name} settings'),
        actions: [
          IconButton(
            tooltip: 'Add setting',
            onPressed: _saving ? null : () => _edit(),
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: SourceBody(
        child: ListView(
          padding: const EdgeInsets.all(Space.lg),
          children: [
            if (_saving) const LinearProgressIndicator(),
            const SectionHeader('Preferences'),
            FutureBuilder<List<SourceSetting>>(
              future: _entries,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return SourceMessage(message(snapshot.error), retry: _reload);
                }
                if (snapshot.connectionState != ConnectionState.done) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: Space.lg),
                    child: LinearProgressIndicator(),
                  );
                }
                final items = snapshot.data ?? const <SourceSetting>[];
                if (items.isEmpty) {
                  return SettingsGroup(
                    children: [
                      ListTile(
                        leading: const Icon(Icons.tune_rounded),
                        title: const Text('No saved settings'),
                        subtitle: const Text(
                          'Add a key/value preference for this WASM source.',
                        ),
                        trailing: FilledButton.tonalIcon(
                          onPressed: _saving ? null : () => _edit(),
                          icon: const Icon(Icons.add_rounded),
                          label: const Text('Add'),
                        ),
                      ),
                    ],
                  );
                }
                return SettingsGroup(
                  children: [
                    for (final entry in items)
                      ActionTile(
                        icon: Icons.tune_rounded,
                        title: entry.key,
                        subtitle: entry.value.isEmpty ? '(empty)' : entry.value,
                        onTap: _saving ? null : () => _edit(existing: entry),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: Space.lg),
            const SectionHeader('Source details'),
            SettingsGroup(
              children: [
                ListTile(
                  leading: const Icon(Icons.extension_outlined),
                  title: Text(source.name),
                  subtitle: Text(
                    '${source.id} · ${source.language} · v${source.versionLabel}',
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.verified_user_outlined),
                  title: const Text('Approved origins'),
                  subtitle: Text(source.effectiveOrigins.join('\n')),
                ),
                if (source.coverOrigins.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.image_outlined),
                    title: const Text('Cover origins'),
                    subtitle: Text(source.coverOrigins.join('\n')),
                  ),
                if (digest.isNotEmpty)
                  ListTile(
                    leading: const Icon(Icons.fingerprint_rounded),
                    title: const Text('SHA-256'),
                    subtitle: Text(digest),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingDialog extends StatefulWidget {
  const _SettingDialog({this.existing});

  final SourceSetting? existing;

  @override
  State<_SettingDialog> createState() => _SettingDialogState();
}

class _SettingDialogState extends State<_SettingDialog> {
  late final _key = TextEditingController(text: widget.existing?.key ?? '');
  late final _value = TextEditingController(text: widget.existing?.value ?? '');
  String? _error;

  @override
  void dispose() {
    _key.dispose();
    _value.dispose();
    super.dispose();
  }

  void _save() {
    final key = _key.text.trim();
    final value = _value.text;
    if (key.isEmpty || key.length > 128 || key.contains('\x00')) {
      setState(() => _error = 'Enter a key between 1 and 128 characters.');
      return;
    }
    if (value.length > 4096 || value.contains('\x00')) {
      setState(() => _error = 'Keep the value within 4096 characters.');
      return;
    }
    Navigator.pop(context, (key: key, value: value));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.existing == null ? 'Add setting' : 'Edit setting'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _key,
          readOnly: widget.existing != null,
          decoration: const InputDecoration(
            labelText: 'Key',
            hintText: 'e.g. mirror_url',
          ),
        ),
        const SizedBox(height: Space.md),
        TextField(
          controller: _value,
          maxLines: 3,
          minLines: 1,
          decoration: const InputDecoration(
            labelText: 'Value',
            hintText: 'Setting value (leave blank to clear)',
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: Space.sm),
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(onPressed: _save, child: const Text('Save')),
    ],
  );
}
