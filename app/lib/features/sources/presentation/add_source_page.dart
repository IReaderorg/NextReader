import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:nextreader/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/presentation/security_controls.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/repositories/directory.dart';
import '../domain/repositories/releases.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'repositories/editor.dart';
import 'repositories/release_policy.dart';
import 'repositories/release_review.dart';
import 'shared.dart';
import 'source_badge.dart';
import 'source_install_controls.dart';
import 'source_install_navigation.dart';
import 'source_list_filters.dart' show sourceTypesLabel;

/// Saving the address is local. Contact still requires Review repository.
List<Widget> sourceSetupActions(
  BuildContext context, {
  required SourceRegistry registry,
  required SaveSelection? onSave,
  RepositoryDirectory? directory,
  WasmSourceBackend? backend,
  VoidCallback? onRepositoryAdded,
  bool enabled = true,
}) {
  final s = context.l10n;
  Future<void> open({required bool local}) async {
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    bool current() =>
        context.mounted &&
        route?.isCurrent == true &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!current()) return;
    Uri? repository;
    if (!local) {
      final store = directory ?? sourceRepositories;
      try {
        await store.load();
      } catch (_) {
        if (context.mounted && current()) {
          notify(context, context.l10n.sourceInstallDirectoryFailed);
        }
        return;
      }
      if (!context.mounted || !current()) return;
      final existing = {for (final pin in store.pins) pin.url};
      final saved = await editRepository(context, store);
      if (!context.mounted || !current() || saved != true) return;
      final added = store.pins.where((pin) => !existing.contains(pin.url));
      final pin = added.singleOrNull;
      onRepositoryAdded?.call();
      if (pin == null || !store.active(pin)) return;
      repository = pin.url;
    }
    if (!context.mounted || !current()) return;
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AddSourcePage(
          repository: repository,
          registry: registry,
          backend: backend,
          chooseLocal: local,
          onSave: onSave,
        ),
      ),
    );
    if (ok == true && context.mounted && current()) {
      notify(context, context.l10n.sourceReportInstalled);
    }
  }

  return [
    FilledButton.tonalIcon(
      onPressed: enabled ? () => open(local: false) : null,
      icon: const Icon(Icons.add_rounded),
      label: Text(s.repositoryAdd),
    ),
    OutlinedButton.icon(
      onPressed: enabled ? () => open(local: true) : null,
      icon: const Icon(Icons.folder_open_rounded),
      label: Text(s.sourceInstallLocal),
    ),
  ];
}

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
    this.chooseLocal = false,
    this.onSave,
  });

  final Uri? repository;
  final WasmRepoIndex? initialIndex;
  final WasmSourceBackend? backend;
  final SourceRegistry? registry;
  final Future<Uint8List?> Function()? pickFile;
  final bool chooseLocal;
  final SaveSelection? onSave;

  @override
  State<AddSourcePage> createState() => _AddSourcePageState();
}

class _AddSourcePageState extends State<AddSourcePage> {
  final _url = TextEditingController();
  final _originsInput = TextEditingController();
  late final SourceRegistry _registry = widget.registry ?? sourceRegistry;
  late final WasmSourceBackend _backend =
      widget.backend ??
      switch (_registry.repository) {
        final WasmSourceBackend backend => backend,
        _ => wasmBackend,
      };

  WasmRepoIndex? _index;
  Uri? _origin;
  LocalWasmPreview? _local;
  InstalledSource? _localPrevious;
  bool _busy = false;
  Source? _installed;
  Uri? _installedFrom;
  String Function(AppStrings)? _progress;
  VoidCallback? _retry;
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
    if (widget.chooseLocal) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            SecurityScope.maybeOf(context)?.sealed != true) {
          _pickLocalWasm();
        }
      });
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
      _retry = null;
      _progress = null;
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
    if (_busy || _installed != null) return;
    FocusScope.of(context).unfocus();
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool active() =>
        mounted &&
        security?.sealed != true &&
        security?.coverSession == session &&
        ModalRoute.of(context)?.isCurrent == true;
    if (!active()) return;
    setState(() {
      _busy = true;
      _error = null;
      _retry = null;
      _progress = (s) => s.sourceManagerRefreshing;
      _index = null;
      _local = null;
    });
    try {
      final uri = _address();
      await _registry.load();
      if (!active()) return;
      final idx = await _backend.fetchRepositoryIndex(uri);
      if (!active()) return;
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
          _error = switch (issue) {
            SourceIssue.invalidLink => (s) => s.sourceInstallAddress,
            SourceIssue.unavailable => (s) => s.sourceInstallRepositoryFailed,
            _ => issue.label,
          };
          if (issue.canRetry) _retry = _loadRepository;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickLocalWasm() async {
    if (_busy || _installed != null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _retry = null;
      _progress = (s) => s.sourceManagerInspecting;
      _index = null;
      _local = null;
    });
    try {
      final bytes = await (widget.pickFile ?? pickWasmFile)();
      if (bytes == null ||
          !mounted ||
          SecurityScope.maybeOf(context)?.sealed == true) {
        return;
      }
      await _registry.load();
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      final Object installer = _backend;
      final options = installer is VariantInstaller
          ? await installer.inspectVariants(bytes)
          : [await _backend.inspectLocalWasm(bytes)];
      if (!mounted ||
          SecurityScope.maybeOf(context)?.sealed == true ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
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
                      subtitle: Text(
                        [
                          item.id,
                          ?sourceTypesLabel(context.l10n, item.supportedTypes),
                        ].join('\n'),
                      ),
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
      setState(() {
        _local = preview;
        _localPrevious = _registry.find(preview.id);
      });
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

  Future<void> _installEntry(
    WasmRepoEntry entry, {
    required bool canInstall,
  }) async {
    if (_busy ||
        _installed != null ||
        !_registry.allows(entry.requiresAdultAccess)) {
      return;
    }
    if (entry.abi != supportedWasmAbi && entry.release == null) {
      setState(
        () => _error = (s) => _registry.allows(entry.requiresAdultAccess)
            ? s.sourceInstallAbi(entry.name, entry.abi, supportedWasmAbi)
            : s.sourceInstallLocked,
      );
      return;
    }
    if (!entry.installable && entry.release == null) {
      setState(() => _error = SourceInstallIssue.dependencyConflict.label);
      return;
    }
    final index = _index;
    final before = _registry.find(entry.id);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final approved = await confirmSourceInstall(
      context,
      entry,
      backend: _backend,
      registry: _registry,
      canInstall: canInstall,
      settings: _backend is RepositoryPolicyStore ? () => _policy(entry) : null,
    );
    if (!approved || !mounted || !canInstall || !entry.installable) return;
    if (index != _index ||
        !identical(before, _registry.find(entry.id)) ||
        !identical(security, SecurityScope.maybeOf(context)) ||
        security?.sealed == true ||
        security?.coverSession != session ||
        ModalRoute.of(context)?.isCurrent != true) {
      setState(() => _error = SourceInstallIssue.changed.label);
      return;
    }
    await _install(
      id: entry.id,
      adult: entry.requiresAdultAccess,
      apply: () async {
        final installed = await _backend.installFromRepo(
          entry,
          approvedOrigins: entry.origins,
          coverOrigins: entry.coverOrigins,
          repository: _origin,
        );
        if (_origin case final repository?) {
          await rememberSourceRepository(repository, name: _index?.name);
        }
        return installed;
      },
    );
  }

  Future<void> _installLocal(LocalWasmPreview preview) async {
    if (!identical(preview, _local) || _busy) return;
    if (!identical(_localPrevious, _registry.find(preview.id))) {
      setState(() {
        _local = null;
        _error = SourceInstallIssue.changed.label;
        _retry = _pickLocalWasm;
      });
      return;
    }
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
      id: preview.id,
      adult: preview.adult,
      localFile: true,
      apply: () async {
        final Object installer = _backend;
        if (installer is VariantInstaller) {
          return installer.installVariant(
            preview,
            approvedOrigins: origins,
            coverOrigins: const [],
          );
        }
        return _backend.installLocalWasm(
          Uint8List.fromList(preview.bytes),
          approvedOrigins: origins,
          coverOrigins: const [],
        );
      },
    );
  }

  Future<void> _install({
    required String id,
    required bool adult,
    required Future<Source> Function() apply,
    bool localFile = false,
  }) async {
    if (_busy ||
        _installed != null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (!_registry.allows(adult) ||
        SecurityScope.maybeOf(context)?.sealed == true) {
      setState(() => _error = SourceInstallIssue.locked.label);
      return;
    }
    final updating = _registry.find(id) != null;
    setState(() {
      _busy = true;
      _error = null;
      _retry = null;
      _progress = (s) =>
          updating ? s.sourceManagerUpdating : s.sourceManagerInstalling;
    });
    try {
      _installed = await apply();
      _installedFrom = localFile ? null : _origin;
    } catch (error) {
      if (!mounted) return;
      final issue = SourceInstallIssue.from(error, localFile: localFile);
      setState(() {
        _busy = false;
        _error = issue.label;
        if (!localFile && _origin != null && _url.text.isNotEmpty) {
          _retry = _loadRepository;
        }
      });
      return;
    }
    await _reloadInstalled();
  }

  // The write has committed. The initial reload must finish even if dismissed.
  Future<void> _reloadInstalled() async {
    final receipt = _installed;
    if (receipt == null) return;
    if (mounted) {
      setState(() {
        _busy = true;
        _error = null;
        _progress = (s) => s.sourceManagerReloading;
      });
    }
    try {
      await _registry.reload();
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = SourceInstallIssue.reload.label;
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (ModalRoute.of(context)?.isCurrent != true) return;
    await offerInstalledBrowse(
      context,
      registry: _registry,
      receipt: receipt,
      repository: _installedFrom,
      onSave: widget.onSave,
    );
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(true);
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
    final existing = _registry.find(entry.id);
    final conflict = existing != null && existing.repository != _origin;
    final same =
        existing != null &&
        !conflict &&
        entry.sha256.isNotEmpty &&
        existing.source.sha256 == entry.sha256 &&
        existing.source.version == entry.version &&
        existing.source.adult == entry.adult &&
        listEquals(existing.source.effectiveOrigins, entry.origins) &&
        listEquals(existing.source.coverOrigins, entry.coverOrigins);
    final reviewOnly =
        release != null && (!entry.installable || conflict || same);
    final stacked = stackSourceAction(context);
    final VoidCallback? review = _busy || (!reviewOnly && (same || conflict))
        ? null
        : () => _installEntry(entry, canInstall: !reviewOnly);
    final Widget? action;
    if (reviewOnly) {
      action = IconButton(
        tooltip: s.repoReleasePackage,
        icon: const Icon(Icons.info_outline_rounded),
        onPressed: review,
      );
    } else if (conflict || same) {
      action = null;
    } else {
      action = FilledButton.tonal(
        onPressed: review,
        child: Text(
          release?.previous == true
              ? s.restore
              : existing == null
              ? s.install
              : s.update,
        ),
      );
    }
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: SourceBadge.repository(_registry, _backend, _origin, entry),
      title: Text(entry.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              summary(entry.origins.join(', '), entry.language, entry.version),
              ?sourceTypesLabel(s, entry.supportedTypes),
              if (release != null) releaseSummary(s, release),
              if (conflict) s.safeSourceOriginReplacement,
              if (same) s.installed,
              if (same && !existing.enabled) s.disabled,
            ].join('\n'),
          ),
          if (stacked && action != null) action,
        ],
      ),
      onTap: review,
      trailing: stacked ? null : action,
    );
  }

  Widget _content(BuildContext context, AsyncSnapshot<void> _) {
    final theme = Theme.of(context);
    final s = context.l10n;
    final error = _error?.call(s);
    final title = AppBar(title: Text(s.sourceInstallTitle));
    if (_installed != null) {
      return Scaffold(
        appBar: title,
        body: SourceBody(
          child: SingleChildScrollView(
            child: _busy
                ? SourceInstallProgress(s.sourceManagerReloading)
                : error != null
                ? SourceMessage(error, retry: _reloadInstalled)
                : SourceMessage(
                    s.sourceReportInstalled,
                    icon: Icons.check_circle_outline,
                    action: TextButton(
                      onPressed: () => Navigator.pop(context, true),
                      child: Text(s.done),
                    ),
                  ),
          ),
        ),
      );
    }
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
      appBar: title,
      bottomNavigationBar: _busy || error != null
          ? SafeArea(
              top: false,
              child: _busy
                  ? SourceInstallProgress(_progress?.call(s) ?? s.loading)
                  : SourceInstallError(
                      error!,
                      retry: _retry,
                      action: _retry == _loadRepository && _index != null
                          ? s.sourceInstallReview
                          : null,
                    ),
            )
          : null,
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
                        _retry = null;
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
                          if (sourceTypesLabel(s, preview.supportedTypes)
                              case final types?)
                            Text(types),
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
