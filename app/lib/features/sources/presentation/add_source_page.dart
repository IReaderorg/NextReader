import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../domain/registry.dart';
import '../domain/repositories/directory.dart';
import '../domain/repositories/releases.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'repositories/release_policy.dart';
import 'repositories/release_review.dart';
import 'shared.dart';
import 'source_badge.dart';
import 'source_install_controls.dart';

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
  String Function(AppStrings)? _error;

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

  Uri _address() => RepositoryPin.indexUrl(_url.text.trim());

  Future<void> _policy([WasmRepoEntry? entry]) async {
    final Object store = _backend;
    if (_busy || store is! RepositoryPolicyStore) return;
    FocusScope.of(context).unfocus();
    Uri url;
    try {
      url = _address();
      if (url.hasQuery) throw const FormatException();
    } catch (_) {
      setState(() => _error = (s) => s.repoReleaseInvalid);
      return;
    }
    setState(() {
      _error = null;
      _busy = true;
    });
    final changed = await editReleasePolicy(
      context,
      store: store,
      directory: sourceRepositories,
      registry: _registry,
      url: url,
      entry: entry,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (changed) _index = null;
    });
  }

  Future<void> _loadRepository() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _index = null;
      _local = null;
    });
    try {
      final uri = _address();
      await _registry.load();
      if (!mounted) return;
      final idx = await _backend.fetchRepositoryIndex(uri);
      if (!mounted) return;
      setState(() {
        _origin = uri;
        _index = idx;
      });
    } on FormatException {
      if (mounted) setState(() => _error = (s) => s.sourceInstallAddress);
    } catch (error) {
      if (mounted) {
        final issue = SourceFailure.reason(error);
        setState(() {
          _error = issue == SourceIssue.unavailable
              ? (s) => s.sourceInstallRepositoryFailed
              : issue.label;
        });
      }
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
      await _registry.load();
      final Object installer = _backend;
      final options = installer is VariantInstaller
          ? await installer.inspectVariants(bytes)
          : [await _backend.inspectLocalWasm(bytes)];
      if (!mounted) return;
      final visible = options
          .where((it) => _registry.allows(it.adult))
          .toList();
      if (visible.isEmpty) {
        setState(() {
          _local = null;
          _error = (s) => s.sourceInstallLocked;
        });
        return;
      }
      final preview = options.length == 1
          ? visible.single
          : await showDialog<LocalWasmPreview>(
              context: context,
              builder: (context) => SimpleDialog(
                title: Text(context.l10n.sourceInstallVariant),
                children: [
                  for (final item in visible)
                    ListTile(
                      title: Text(item.name),
                      subtitle: Text(item.id),
                      trailing: Text(item.language),
                      onTap: () => Navigator.pop(context, item),
                    ),
                ],
              ),
            );
      if (!mounted || preview == null || !_registry.allows(preview.adult)) {
        return;
      }
      _originsInput.text = preview.baseUrls.join('\n');
      setState(() => _local = preview);
    } catch (error) {
      if (mounted) {
        final issue = SourceFailure.reason(error);
        setState(() {
          _local = null;
          _error =
              issue == SourceIssue.unavailable ||
                  issue == SourceIssue.invalidSource
              ? (s) => s.sourceInstallInspectFailed
              : issue.label;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installEntry(WasmRepoEntry entry) async {
    if (_busy || !_registry.allows(entry.requiresAdultAccess)) return;
    if (entry.abi != supportedWasmAbi && entry.release == null) {
      setState(
        () => _error = (s) => _registry.allows(entry.requiresAdultAccess)
            ? s.sourceInstallAbi(entry.name, entry.abi, supportedWasmAbi)
            : s.sourceInstallLocked,
      );
      return;
    }
    final index = _index;
    final approved = await confirmSourceInstall(
      context,
      entry,
      backend: _backend,
      registry: _registry,
      settings: _backend is RepositoryPolicyStore ? () => _policy(entry) : null,
    );
    if (!approved || !mounted || index != _index || !entry.installable) return;
    await _install(
      adult: entry.requiresAdultAccess,
      apply: () async {
        await _backend.installFromRepo(
          entry,
          approvedOrigins: entry.origins,
          coverOrigins: entry.coverOrigins,
          repository: _origin,
        );
        if (_origin case final repository?) {
          await rememberSourceRepository(repository, name: _index?.name);
        }
      },
    );
  }

  Future<void> _installLocal(LocalWasmPreview preview) async {
    final origins = _originsInput.text
        .split(RegExp(r'[\r\n,]+'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (origins.isEmpty) {
      setState(() => _error = (s) => s.sourceInstallNeedsOrigins);
      return;
    }
    await _install(
      adult: preview.adult,
      localFile: true,
      apply: () async {
        final Object installer = _backend;
        if (installer is VariantInstaller) {
          await installer.installVariant(
            preview,
            approvedOrigins: origins,
            coverOrigins: const [],
          );
          return;
        }
        await _backend.installLocalWasm(
          Uint8List.fromList(preview.bytes),
          approvedOrigins: origins,
          coverOrigins: const [],
        );
      },
    );
  }

  Future<void> _install({
    required bool adult,
    required Future<void> Function() apply,
    bool localFile = false,
  }) async {
    if (!_registry.allows(adult)) {
      setState(() => _error = SourceInstallIssue.locked.label);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    var installed = false;
    try {
      await apply();
      installed = true;
      await _registry.reload();
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      final issue = installed
          ? SourceInstallIssue.reload
          : SourceInstallIssue.from(error, localFile: localFile);
      if (mounted) setState(() => _error = issue.label);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) =>
      StreamBuilder<void>(stream: _registry.changes, builder: _content);

  Widget _row(WasmRepoEntry entry) {
    final s = context.l10n;
    final release = entry.release;
    final summary = entry.adult
        ? s.sourceInstallAdultSummary
        : s.sourceInstallSummary;
    final reviewOnly = release != null && !entry.installable;
    void review() => _installEntry(entry);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SourceBadge.repository(_registry, _backend, _origin, entry),
      title: Text(entry.name),
      subtitle: Text(
        [
          summary(entry.origins.join(', '), entry.language, entry.version),
          if (release != null) releaseSummary(s, release),
        ].join('\n'),
      ),
      onTap: _busy ? null : review,
      trailing: reviewOnly
          ? IconButton(
              tooltip: s.repoReleasePackage,
              icon: const Icon(Icons.info_outline_rounded),
              onPressed: _busy ? null : review,
            )
          : FilledButton.tonal(
              onPressed: _busy ? null : review,
              child: Text(
                release?.previous == true
                    ? s.restore
                    : _registry.find(entry.id) == null
                    ? s.install
                    : s.update,
              ),
            ),
    );
  }

  Widget _content(BuildContext context, AsyncSnapshot<void> _) {
    final theme = Theme.of(context);
    final s = context.l10n;
    final error = _error?.call(s);
    final index = _index;
    final visible = index == null
        ? const <WasmRepoEntry>[]
        : index.sources
              .where((entry) => _registry.allows(entry.requiresAdultAccess))
              .toList(growable: false);
    final hiddenAdult = index == null
        ? 0
        : index.sources.length - visible.length;

    return Scaffold(
      appBar: AppBar(title: Text(s.sourceInstallTitle)),
      body: SourceBody(
        child: ListView.builder(
          padding: Space.sheet,
          itemCount: visible.length + 1,
          itemBuilder: (context, position) {
            if (position > 0) return _row(visible[position - 1]);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.sourceInstallIntro,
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
                  decoration: InputDecoration(
                    labelText: s.sourceInstallUrl,
                    hintText: s.sourceInstallExample,
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _loadRepository(),
                  onChanged: (_) {
                    if (_origin != null || _index != null || _error != null) {
                      setState(() {
                        _index = null;
                        _origin = null;
                        _error = null;
                      });
                    }
                  },
                ),
                const SizedBox(height: Space.sm),
                Wrap(
                  spacing: Space.sm,
                  runSpacing: Space.sm,
                  children: [
                    FilledButton.icon(
                      onPressed: _busy ? null : _loadRepository,
                      icon: const Icon(Icons.cloud_download_outlined),
                      label: Text(s.sourceInstallReview),
                    ),
                    if (_backend is RepositoryPolicyStore)
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _policy,
                        icon: const Icon(Icons.verified_user_outlined),
                        label: Text(s.repoReleasePolicy),
                      ),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickLocalWasm,
                      icon: const Icon(Icons.folder_open_rounded),
                      label: Text(s.sourceInstallLocal),
                    ),
                    if (_registry.showAdult) const AdultAccessButton(),
                  ],
                ),
                if (_busy) ...[
                  const SizedBox(height: Space.md),
                  const LinearProgressIndicator(),
                ],
                if (error != null) ...[
                  const SizedBox(height: Space.md),
                  Text(error, style: TextStyle(color: theme.colorScheme.error)),
                ],
                if (_local case final preview?
                    when !_registry.allows(preview.adult)) ...[
                  const SizedBox(height: Space.md),
                  Text(s.sourceInstallLocked),
                ] else if (_local case final preview?) ...[
                  const SizedBox(height: Space.lg),
                  Card(
                    child: Padding(
                      padding: Space.sheet,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            preview.name,
                            style: theme.textTheme.titleMedium,
                          ),
                          Text(
                            s.sourceInstallSummary(
                              preview.id,
                              preview.language,
                              preview.version,
                            ),
                          ),
                          if (preview.description.isNotEmpty) ...[
                            const SizedBox(height: Space.xs),
                            Text(preview.description),
                          ],
                          const SizedBox(height: Space.sm),
                          Text(
                            s.sourceReportFingerprint(preview.sha256),
                            style: theme.textTheme.bodySmall,
                          ),
                          const SizedBox(height: Space.md),
                          TextField(
                            controller: _originsInput,
                            enabled: !_busy,
                            textDirection: TextDirection.ltr,
                            minLines: 1,
                            maxLines: 4,
                            decoration: InputDecoration(
                              labelText: s.sourceInstallOrigins,
                              border: const OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: Space.md),
                          FilledButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _installLocal(preview),
                            icon: const Icon(Icons.verified_user_outlined),
                            label: Text(s.sourceInstallApproveLocal),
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
                        ? s.sourceInstallAvailable(visible.length)
                        : s.sourceInstallNamedCount(index.name, visible.length),
                    style: theme.textTheme.titleMedium,
                  ),
                  if (index.review case final review?)
                    Text(
                      indexSummary(s, review),
                      style: theme.textTheme.bodySmall,
                    ),
                  if (hiddenAdult > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: Space.xs),
                      child: Text(
                        s.sourceInstallHidden(hiddenAdult),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  const SizedBox(height: Space.sm),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
