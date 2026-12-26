import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/controls.dart' hide notify;
import 'package:nextreader/design/theme.dart';

import '../../../../l10n/app_strings.dart';
import '../../../security/security_controller.dart';
import '../../domain/registry.dart';
import '../../domain/repositories/directory.dart';
import '../../domain/repositories/releases.dart';
import '../../domain/source.dart';
import '../shared.dart';

String releaseChannel(AppStrings s, String? channel) => switch (channel) {
  'stable' => s.repoReleaseStable,
  'beta' => s.repoReleaseBeta,
  'development' => s.repoReleaseDevelopment,
  null => s.repoReleaseInherit,
  _ => s.unknown,
};

/// Opens stored preferences locally. Saving does not contact the publisher.
Future<bool> editReleasePolicy(
  BuildContext context, {
  required RepositoryPolicyStore store,
  required RepositoryDirectory directory,
  required SourceRegistry registry,
  required Uri url,
  WasmRepoEntry? entry,
}) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  bool active() =>
      context.mounted &&
      security?.sealed != true &&
      security?.coverSession == session &&
      registry.allows(entry?.adult ?? false);
  if (!active()) return false;
  try {
    await directory.load();
    await registry.load();
    final policy = await store.repositoryPolicy(url);
    final pin = directory.pins.where((pin) => pin.url == url).firstOrNull;
    if (!context.mounted || !active()) return false;
    final changed = await sheet<bool>(
      context,
      sourceAccess(
        registry,
        entry?.adult ?? false,
        (_) => _PolicyEditor(
          policy: policy,
          store: store,
          directory: directory,
          registry: registry,
          url: url,
          pin: pin,
          entry: entry,
          active: active,
        ),
      ),
    );
    if (context.mounted && changed == true) {
      notify(context, context.l10n.repoReleaseSaved);
    }
    return changed == true;
  } catch (error) {
    if (context.mounted && active()) {
      notify(context, sourceMessage(context.l10n, error));
    }
    return false;
  }
}

class _PolicyEditor extends StatefulWidget {
  const _PolicyEditor({
    required this.policy,
    required this.store,
    required this.directory,
    required this.registry,
    required this.url,
    required this.pin,
    required this.entry,
    required this.active,
  });

  final RepositoryPolicy policy;
  final RepositoryPolicyStore store;
  final RepositoryDirectory directory;
  final SourceRegistry registry;
  final Uri url;
  final RepositoryPin? pin;
  final WasmRepoEntry? entry;
  final bool Function() active;

  @override
  State<_PolicyEditor> createState() => _PolicyEditorState();
}

class _PolicyEditorState extends State<_PolicyEditor> {
  late final _key = TextEditingController(text: widget.policy.publicKey);
  late final _mirror = TextEditingController(text: widget.policy.mirrorUrl);
  late String _channel = widget.policy.channel;
  late final _packages = {
    for (final item in widget.policy.packages) item.id: item,
  };
  final _changed = <String>{};
  bool _saving = false;
  SourceIssue? _error;

  @override
  void dispose() {
    _key.dispose();
    _mirror.dispose();
    super.dispose();
  }

  Map<String, String> _available() {
    final registry = widget.registry;
    if (widget.entry case final entry?) {
      return {if (registry.allows(entry.adult)) entry.id: entry.name};
    }
    return {
      if (registry.allows(true))
        for (final item in widget.policy.packages) item.id: item.id,
      for (final item in registry.entries)
        if (item.repository == widget.url) item.source.id: item.source.name,
    };
  }

  PackagePreference _preference(String id) =>
      _packages[id] ?? (id: id, channel: null, updates: 'review');

  void _update(String id, String? channel, bool hold) {
    setState(() {
      _changed.add(id);
      if (channel == null && !hold) {
        _packages.remove(id);
      } else {
        _packages[id] = (
          id: id,
          channel: channel,
          updates: hold ? 'hold' : 'review',
        );
      }
    });
  }

  bool _active() {
    if (!mounted || !widget.active()) return false;
    final pin = widget.directory.pins
        .where((pin) => pin.url == widget.url)
        .firstOrNull;
    final available = _available();
    return identical(pin, widget.pin) && _changed.every(available.containsKey);
  }

  Future<void> _save() async {
    if (_saving) return;
    if (!_active()) {
      setState(() => _error = SourceIssue.releaseExpired);
      return;
    }
    FocusScope.of(context).unfocus();
    final s = context.l10n;
    final key = _key.text.trim();
    final mirror = _mirror.text.trim();
    final RepositoryPolicy proposal = (
      revision: widget.policy.revision,
      publicKey: key.isEmpty ? null : key,
      mirrorUrl: mirror.isEmpty ? null : mirror,
      channel: _channel,
      packages: _packages.values.toList(growable: false),
    );
    final details = [
      s.repoReleasePrimary,
      widget.url.toString(),
      if (widget.pin == null) s.repoReleasePinHint,
      if (widget.policy.publicKey != null && key.isEmpty) s.repoReleaseUnpin,
      if (key.isEmpty) s.repoReleaseUnsigned else ...[s.repoReleaseKey, key],
      if (mirror.isNotEmpty || widget.policy.mirrorUrl != null) ...[
        s.repoReleaseMirror,
        if (mirror.isEmpty) s.disabled else mirror,
      ],
      releaseChannel(s, _channel),
      for (final id in _changed) ...[
        '',
        s.sourceReportId(id),
        releaseChannel(s, _preference(id).channel),
        if (_preference(id).updates == 'hold')
          s.repoReleaseHold
        else
          s.repoReleaseReview,
      ],
    ];
    final confirmed = await confirmReaderAction(
      context,
      s.repoReleaseApply,
      details.join('\n'),
      action: s.approve,
    );
    if (!mounted || !confirmed) return;
    if (!_active()) {
      setState(() => _error = SourceIssue.releaseExpired);
      return;
    }
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      await widget.store.configureRepository(
        widget.url,
        proposal,
        approved: _active,
      );
      if (_active() && widget.pin == null) {
        await widget.directory.save(widget.url.host, widget.url.toString());
      }
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = SourceFailure.reason(error);
          _saving = false;
        });
      }
    }
  }

  Widget _channels(
    String? selected,
    ValueChanged<String?> changed, {
    bool inherit = false,
  }) {
    final s = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          s.repoReleaseChannel,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        Wrap(
          spacing: Space.sm,
          children: [
            for (final choice in [
              if (inherit) null,
              'stable',
              'beta',
              'development',
            ])
              ChoiceChip(
                label: Text(releaseChannel(s, choice)),
                selected: choice == selected,
                onSelected: _saving ? null : (_) => changed(choice),
              ),
          ],
        ),
      ],
    );
  }

  Widget _package(String id) {
    final s = context.l10n;
    final item = _preference(id);
    final held = item.updates == 'hold';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _channels(
          item.channel,
          (value) => _update(id, value, held),
          inherit: true,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(s.repoReleaseHold),
          subtitle: Text(s.repoReleaseHeldHint),
          value: held,
          onChanged: _saving
              ? null
              : (value) => _update(id, item.channel, value),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: widget.registry.changes,
    builder: (context, _) {
      final s = context.l10n;
      final theme = Theme.of(context);
      final entries = _available().entries.toList(growable: false);
      final package = widget.entry;
      return ListView.builder(
        padding: Space.sheet,
        shrinkWrap: true,
        itemCount: entries.length + 2,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  package == null ? s.repoReleasePolicy : s.repoReleasePackage,
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: Space.md),
                Text(s.repoReleasePrimary, style: theme.textTheme.labelLarge),
                SelectableText(
                  widget.url.toString(),
                  textDirection: TextDirection.ltr,
                ),
                if (widget.pin == null) Text(s.repoReleasePinHint),
                const SizedBox(height: Space.md),
                if (package == null) ...[
                  Text(s.repoReleasePolicyHint),
                  const SizedBox(height: Space.md),
                  for (final field in [_key, _mirror]) ...[
                    TextField(
                      controller: field,
                      enabled: !_saving,
                      autocorrect: false,
                      enableSuggestions: false,
                      keyboardType: field == _mirror
                          ? TextInputType.url
                          : TextInputType.text,
                      textDirection: TextDirection.ltr,
                      maxLines: 3,
                      minLines: 1,
                      decoration: InputDecoration(
                        labelText: field == _key
                            ? s.repoReleaseKey
                            : s.repoReleaseMirror,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: Space.md),
                  ],
                  _channels(
                    _channel,
                    (value) => setState(() => _channel = value!),
                  ),
                  if (entries.isNotEmpty) ...[
                    const Divider(),
                    Text(
                      s.repoReleasePackage,
                      style: theme.textTheme.titleMedium,
                    ),
                  ],
                ],
              ],
            );
          }
          if (index <= entries.length) {
            final item = entries[index - 1];
            if (package != null) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(item.value, style: theme.textTheme.titleMedium),
                  Text(s.sourceReportId(item.key)),
                  const SizedBox(height: Space.md),
                  _package(item.key),
                ],
              );
            }
            return ExpansionTile(
              key: ValueKey(item.key),
              tilePadding: EdgeInsets.zero,
              title: Text(item.value),
              subtitle: Text(s.sourceReportId(item.key)),
              children: [_package(item.key)],
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error case final issue?)
                Text(
                  issue.label(s),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              const SizedBox(height: Space.md),
              FilledButton(
                onPressed: _saving || package != null && _changed.isEmpty
                    ? null
                    : _save,
                child: Text(s.repoReleaseApply),
              ),
              if (_saving) const LinearProgressIndicator(),
            ],
          );
        },
      );
    },
  );
}
