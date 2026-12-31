import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/theme.dart';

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
import 'source_package_tile.dart';

/// Saving the address is local. Contact still requires Review repository.
Future<void> openSourceSetup(
  BuildContext context, {
  required bool local,
  required SourceRegistry registry,
  required SaveSelection? onSave,
  RepositoryDirectory? directory,
  WasmSourceBackend? backend,
  VoidCallback? onRepositoryAdded,
  bool Function()? ownerActive,
}) async {
  final security = SecurityScope.maybeOf(context);
  final session = security?.coverSession;
  final route = ModalRoute.of(context);
  bool current() =>
      context.mounted &&
      ownerActive?.call() != false &&
      route?.isCurrent == true &&
      identical(security, SecurityScope.maybeOf(context)) &&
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
    // The Browse hub can review the saved address inline.
    if (onRepositoryAdded != null) {
      onRepositoryAdded();
      return;
    }
    if (pin == null || !store.active(pin)) return;
    repository = pin.url;
  }
  if (!context.mounted || !current()) return;
  final ok = await Navigator.of(context).push<bool>(
    MaterialPageRoute(
      builder: (_) => AddSourcePage(
        repository: repository,
        directory: directory,
        registry: registry,
        backend: backend,
        ownerActive: ownerActive,
        chooseLocal: local,
        onSave: onSave,
      ),
    ),
  );
  if (ok == true && context.mounted && current()) {
    notify(context, context.l10n.sourceReportInstalled);
  }
}

List<Widget> sourceSetupActions(
  BuildContext context, {
  required SourceRegistry registry,
  required SaveSelection? onSave,
  RepositoryDirectory? directory,
  WasmSourceBackend? backend,
  VoidCallback? onRepositoryAdded,
  bool Function()? ownerActive,
  bool enabled = true,
  bool includeFile = true,
}) {
  final s = context.l10n;
  Future<void> open({required bool local}) => openSourceSetup(
    context,
    local: local,
    registry: registry,
    onSave: onSave,
    directory: directory,
    backend: backend,
    onRepositoryAdded: onRepositoryAdded,
    ownerActive: ownerActive,
  );
  return [
    FilledButton.tonalIcon(
      onPressed: enabled ? () => open(local: false) : null,
      icon: const Icon(Icons.add_rounded),
      label: Text(s.repositoryAdd),
    ),
    if (includeFile)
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
    this.directory,
    this.initialIndex,
    this.backend,
    this.registry,
    this.pickFile,
    this.chooseLocal = false,
    this.ownerActive,
    this.onSave,
  });

  final Uri? repository;
  final RepositoryDirectory? directory;
  final WasmRepoIndex? initialIndex;
  final WasmSourceBackend? backend;
  final SourceRegistry? registry;
  final Future<Uint8List?> Function()? pickFile;
  final bool chooseLocal;
  // The originating tab can be rebound while this route is on top.
  final bool Function()? ownerActive;
  final SaveSelection? onSave;

  @override
  State<AddSourcePage> createState() => _AddSourcePageState();
}

class _AddSourcePageState extends State<AddSourcePage> {
  final _url = TextEditingController();
  final _originsInput = TextEditingController();
  RepositoryDirectory get _directory => widget.directory ?? sourceRepositories;
  SourceRegistry get _registry => widget.registry ?? sourceRegistry;
  WasmSourceBackend get _backend =>
      widget.backend ??
      switch (_registry.repository) {
        final WasmSourceBackend backend => backend,
        _ => wasmBackend,
      };

  WasmRepoIndex? _index;
  Uri? _origin;
  RepositoryPin? _pin;
  LocalWasmPreview? _local;
  List<LocalWasmPreview> _localBundle = const [];
  InstalledSource? _localPrevious;
  bool Function()? _localSession;
  int _generation = 0;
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
      _pin = _savedPin(_origin);
    }
    if (widget.initialIndex != null) {
      _index = widget.initialIndex;
    }
    if (widget.chooseLocal) {
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            generation == _generation &&
            ModalRoute.of(context)?.isCurrent == true &&
            SecurityScope.maybeOf(context)?.sealed != true) {
          _pickLocalWasm();
        }
      });
    } else if (widget.repository != null && widget.initialIndex == null) {
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            generation == _generation &&
            ModalRoute.of(context)?.isCurrent == true &&
            SecurityScope.maybeOf(context)?.sealed != true) {
          _loadRepository(force: false);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant AddSourcePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.registry, widget.registry) &&
        identical(oldWidget.backend, widget.backend) &&
        identical(oldWidget.directory, widget.directory) &&
        identical(oldWidget.initialIndex, widget.initialIndex) &&
        oldWidget.repository == widget.repository) {
      return;
    }
    _generation++;
    _url.text = widget.repository?.toString() ?? '';
    _origin = widget.repository;
    _pin = _savedPin(_origin);
    _index = widget.initialIndex;
    _clearLocal();
    _busy = false;
    _installed = null;
    _installedFrom = null;
    _retry = null;
    _progress = null;
    _error = null;
  }

  void _clearLocal() {
    _local = null;
    _localBundle = const [];
    _localPrevious = null;
    _localSession = null;
    _originsInput.clear();
  }

  bool Function() _reviewSession() {
    final generation = _generation;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    return () =>
        _bound &&
        generation == _generation &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session;
  }

  bool get _visible =>
      mounted &&
      ModalRoute.of(context)?.isCurrent == true &&
      SecurityScope.maybeOf(context)?.sealed != true;

  bool get _bound => mounted && widget.ownerActive?.call() != false;

  bool _canStart() {
    if (!_visible) return false;
    if (_bound) return true;
    notify(context, context.l10n.sourceRecoveryUnavailable);
    return false;
  }

  @override
  void dispose() {
    _url.dispose();
    _originsInput.dispose();
    super.dispose();
  }

  Uri _address() => RepositoryPin.indexUrl(_url.text.trim());

  RepositoryPin? _savedPin(Uri? url) =>
      _directory.pins.where((pin) => pin.url == url).firstOrNull;

  bool _currentPin(Uri? url, RepositoryPin? pin) =>
      identical(_savedPin(url), pin) && pin?.enabled != false;

  Future<void> _policy([WasmRepoEntry? entry]) async {
    final Object store = _backend;
    if (_busy || !_canStart() || store is! RepositoryPolicyStore) return;
    final generation = _generation;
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
      directory: _directory,
      registry: _registry,
      url: url,
      entry: entry,
    );
    if (!mounted || generation != _generation) return;
    setState(() {
      _busy = false;
      if (changed) _index = null;
    });
  }

  Future<void> _loadRepository({bool force = true}) async {
    if (_busy || _installed != null || !_canStart()) return;
    FocusScope.of(context).unfocus();
    final generation = _generation;
    final session = _reviewSession();
    bool active() => session() && _visible;
    final previous = _index;
    Uri? requested;
    setState(() {
      _busy = true;
      _error = null;
      _retry = null;
      _progress = (s) => s.sourceManagerRefreshing;
      _index = null;
      _clearLocal();
    });
    try {
      final uri = _address();
      requested = uri;
      await _registry.load();
      if (!active()) return;
      await _directory.load();
      if (!active()) return;
      final pin = _savedPin(uri);
      if (pin?.enabled == false) {
        throw const SourceFailure(SourceIssue.repoUnavailable);
      }
      final report = pin == null
          ? null
          : force
          ? await _directory.refresh(pin)
          : await _directory.loadCached(pin);
      final Object backend = _backend;
      final idx =
          report?.index ??
          (!force && backend is CachedRepositoryReader
              ? await backend.fetchRepositoryIndexCached(uri)
              : await _backend.fetchRepositoryIndex(uri));
      if (!active()) return;
      if (!_currentPin(uri, report?.pin)) {
        throw const SourceFailure(SourceIssue.repoChanged);
      }
      if (force) {
        unawaited(
          syncRepositoryExtractors(
            backend: _backend,
            registry: _registry,
            index: idx,
            repository: uri,
            active: session,
          ),
        );
      }
      setState(() {
        _origin = uri;
        _pin = report?.pin;
        _index = idx;
      });
    } on FormatException {
      if (active()) setState(() => _error = (s) => s.sourceInstallAddress);
    } catch (error) {
      if (active()) {
        final issue = SourceFailure.reason(error);
        setState(() {
          if (requested != null &&
              requested == _origin &&
              _currentPin(_origin, _pin)) {
            _index = previous?.retained();
          }
          _error = switch (issue) {
            SourceIssue.invalidLink => (s) => s.sourceInstallAddress,
            SourceIssue.unavailable => (s) => s.sourceInstallRepositoryFailed,
            _ => issue.label,
          };
          if (issue.canRetry) _retry = _loadRepository;
        });
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _pickLocalWasm() async {
    if (_busy || _installed != null || !_canStart()) return;
    FocusScope.of(context).unfocus();
    final generation = _generation;
    final registry = _registry;
    final security = SecurityScope.maybeOf(context);
    bool active() =>
        _bound &&
        generation == _generation &&
        identical(security, SecurityScope.maybeOf(context)) &&
        _visible;
    setState(() {
      _busy = true;
      _error = null;
      _retry = null;
      _progress = (s) => s.sourceManagerInspecting;
      _index = null;
      _clearLocal();
    });
    try {
      final bytes = await (widget.pickFile ?? pickWasmFile)();
      if (bytes == null || !mounted || !active()) return;
      // The native picker may background the app. Bind only the returned
      // selection to the session that will inspect and approve its bytes.
      final session = _reviewSession();
      await registry.load();
      if (!mounted || !session() || !_visible) return;
      final snapshot = registry.entries;
      final Object installer = _backend;
      final options = installer is VariantInstaller
          ? await installer.inspectVariants(bytes)
          : [await _backend.inspectLocalWasm(bytes)];
      if (!mounted || !active()) return;
      bool current() => session() && identical(snapshot, registry.entries);
      if (!current()) {
        _staleLocal();
        return;
      }
      final visible = options.where((it) => registry.allows(it.adult)).toList();
      if (visible.isEmpty) {
        setState(() {
          _local = null;
          _error = (s) => s.sourceInstallLocked;
        });
        return;
      }
      final preview = visible.first;
      if (!current() || !registry.allows(preview.adult)) {
        _staleLocal();
        return;
      }
      _originsInput.text = preview.baseUrls.join('\n');
      setState(() {
        _local = preview;
        _localBundle = List.unmodifiable(visible);
        _localPrevious = registry.find(preview.id);
        // A hidden adult package can have no installed row to invalidate.
        _localSession = preview.adult ? current : session;
      });
    } catch (error) {
      if (active()) {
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
      if (mounted && generation == _generation) {
        setState(() => _busy = false);
      }
    }
  }

  void _staleLocal() {
    setState(() {
      _busy = false;
      _clearLocal();
      _error = SourceInstallIssue.changed.label;
      _retry = _pickLocalWasm;
    });
  }

  Future<void> _installEntry(
    WasmRepoEntry entry, {
    required InstalledSource? expected,
    required bool canInstall,
  }) async {
    if (_busy ||
        entry.cachedOnly ||
        _installed != null ||
        !_canStart() ||
        !_registry.allows(entry.requiresAdultAccess)) {
      return;
    }
    final index = _index;
    final origin = _origin;
    final pin = _pin;
    final session = _reviewSession();
    final snapshot = _registry.entries;
    bool current() =>
        session() &&
        identical(index, _index) &&
        origin == _origin &&
        _currentPin(origin, pin) &&
        (entry.dependencyPlan.isEmpty ||
            identical(snapshot, _registry.entries)) &&
        identical(expected, _registry.find(entry.id));
    if (index == null || !index.sources.contains(entry) || !current()) {
      _staleRepository();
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
    if (!canInstall || !entry.installable) {
      await reviewRepositoryRelease(
        context,
        entry,
        registry: _registry,
        store: _backend is RepositoryPolicyStore
            ? _backend as RepositoryPolicyStore
            : null,
        details: entry.id,
        title: entry.name,
        canInstall: false,
        settings: _backend is RepositoryPolicyStore
            ? () => _policy(entry)
            : null,
      );
      return;
    }
    if (!await confirmSourceInstall(context, entry)) return;
    if (!session() || !_visible) return;
    if (!current()) {
      _staleRepository();
      return;
    }
    await _install(
      id: entry.id,
      adult: entry.requiresAdultAccess,
      current: current,
      apply: () async {
        final repoDeps = collectRepositoryDependencyIds(index.sources);
        final companions = companionProvidersFor(
          entry,
          index.sources,
          dependencyIds: repoDeps,
          isProvider: (candidate) => isProviderOnlyEntry(
            candidate,
            installedExtractorOnly:
                _registry.find(candidate.id)?.source.extractorOnly ?? false,
            dependencyIds: repoDeps,
          ),
          isAlreadyCurrent: (candidate) {
            final existing = _registry.find(candidate.id);
            return existing != null &&
                existing.repository == origin &&
                existing.source.version >= candidate.version &&
                (candidate.sha256.isEmpty ||
                    existing.source.sha256 == candidate.sha256);
          },
        );
        for (final dep in companions.before) {
          if (!_registry.allows(dep.requiresAdultAccess)) break;
          await _backend.installFromRepo(
            dep,
            approvedOrigins: dep.origins,
            coverOrigins: dep.coverOrigins,
            repository: origin,
          );
        }
        final installed = await _backend.installFromRepo(
          entry,
          approvedOrigins: entry.origins,
          coverOrigins: entry.coverOrigins,
          repository: origin,
        );
        for (final provider in companions.after) {
          if (!_registry.allows(provider.requiresAdultAccess)) break;
          try {
            await _backend.installFromRepo(
              provider,
              approvedOrigins: provider.origins,
              coverOrigins: provider.coverOrigins,
              repository: origin,
            );
          } catch (_) {
            // Optional companion providers must never block the main source.
          }
        }
        // A saved pin may have been explicitly forgotten during installation.
        // Never re-add that pin or write an injected directory to global state.
        if (origin != null &&
            pin == null &&
            session() &&
            identical(_directory, sourceRepositories)) {
          await rememberSourceRepository(origin, name: index.name);
        }
        return installed;
      },
    );
  }

  void _staleRepository() {
    setState(() {
      _busy = false;
      _index = null;
      _error = SourceInstallIssue.changed.label;
      _retry = _url.text.isEmpty ? null : _loadRepository;
    });
  }

  Future<void> _installLocal(LocalWasmPreview preview) async {
    if (!identical(preview, _local) || _busy || !_canStart()) return;
    if (_localSession?.call() != true ||
        !identical(_localPrevious, _registry.find(preview.id))) {
      _staleLocal();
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
      current: () =>
          identical(preview, _local) &&
          _localSession?.call() == true &&
          identical(_localPrevious, _registry.find(preview.id)),
      apply: () async {
        final Object installer = _backend;
        if (installer is VariantInstaller) {
          final primary = await installer.installVariant(
            preview,
            approvedOrigins: origins,
            coverOrigins: const [],
          );
          for (final sibling in _localBundle) {
            if (sibling.id == preview.id ||
                !_registry.allows(sibling.adult) ||
                sibling.baseUrls.isEmpty) {
              continue;
            }
            try {
              await installer.installVariant(
                sibling,
                approvedOrigins: sibling.baseUrls,
                coverOrigins: const [],
              );
            } catch (_) {
              // Keep primary installation intact if a sibling provider fails.
            }
          }
          return primary;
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
    required bool Function() current,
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
    final registry = _registry;
    final generation = _generation;
    final session = _reviewSession();
    final origin = localFile ? null : _origin;
    final updating = registry.find(id) != null;
    setState(() {
      _busy = true;
      _error = null;
      _retry = null;
      _progress = (s) =>
          updating ? s.sourceManagerUpdating : s.sourceManagerInstalling;
    });
    final Source receipt;
    try {
      await registry.load();
      if (!mounted || generation != _generation) return;
      if (!current() || !_visible || !registry.allows(adult)) {
        if (localFile) {
          _staleLocal();
        } else {
          _staleRepository();
        }
        return;
      }
      receipt = await apply();
    } catch (error) {
      if (!mounted || generation != _generation) return;
      final issue = SourceInstallIssue.from(error, localFile: localFile);
      setState(() {
        _busy = false;
        _error = issue.label;
        if (issue == SourceInstallIssue.changed ||
            issue == SourceInstallIssue.mismatch ||
            issue == SourceInstallIssue.releaseExpired ||
            issue == SourceInstallIssue.package) {
          _index = null;
          if (localFile) {
            _clearLocal();
            _retry = _pickLocalWasm;
          }
        }
        if (!localFile && _origin != null && _url.text.isNotEmpty) {
          _retry = _loadRepository;
        }
      });
      return;
    }
    if (mounted && generation == _generation) {
      _installed = receipt;
      _installedFrom = origin;
      _index = null;
      _clearLocal();
    }
    await _reloadInstalled(registry, generation, session);
  }

  // The write has committed. The initial reload must finish even if dismissed.
  Future<void> _reloadInstalled(
    SourceRegistry registry,
    int generation,
    bool Function() session,
  ) async {
    if (mounted && generation == _generation) {
      setState(() {
        _busy = true;
        _error = null;
        _progress = (s) => s.sourceManagerReloading;
      });
    }
    try {
      await registry.reload();
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() {
          _busy = false;
          _error = SourceInstallIssue.reload.label;
        });
      }
      return;
    }
    if (!mounted || generation != _generation) return;
    setState(() => _busy = false);
    final receipt = _installed;
    if (receipt == null || !session() || !_visible) return;
    await offerInstalledBrowse(
      context,
      registry: registry,
      receipt: receipt,
      repository: _installedFrom,
      onSave: widget.onSave,
    );
    if (mounted && session() && _visible) {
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
    final VoidCallback? review =
        _busy || entry.cachedOnly || (!reviewOnly && (same || conflict))
        ? null
        : () =>
              _installEntry(entry, expected: existing, canInstall: !reviewOnly);
    final Widget? action;
    if (entry.cachedOnly) {
      action = null;
    } else if (reviewOnly) {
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
    return SourcePackageTile(
      leading: SourceBadge.repository(
        _registry,
        _backend,
        _origin,
        entry,
        active: () => _bound && _currentPin(_origin, _pin),
      ),
      title: Text(entry.name),
      subtitle: Text(
        [
          summary(entry.origins.join(', '), entry.language, entry.version),
          ?sourceTypesLabel(s, entry.supportedTypes),
          if (release != null) releaseSummary(s, release),
          if (conflict) s.safeSourceOriginReplacement,
          if (same) s.installed,
          if (same && !existing.enabled) s.disabled,
          if (entry.cachedOnly) s.sourceHealthUnavailable,
        ].join('\n'),
      ),
      onTap: review,
      action: action,
    );
  }

  Widget _content(BuildContext context, AsyncSnapshot<void> _) {
    final theme = Theme.of(context);
    final s = context.l10n;
    final error = _error?.call(s);
    final title = AppBar(title: Text(s.sourceInstallTitle));
    if (!_bound) {
      return Scaffold(
        appBar: title,
        body: SourceBody(
          child: SingleChildScrollView(
            child: SourceMessage(s.sourceRecoveryUnavailable),
          ),
        ),
      );
    }
    if (_installed != null) {
      return Scaffold(
        appBar: title,
        body: SourceBody(
          child: SingleChildScrollView(
            child: _busy
                ? SourceInstallProgress(s.sourceManagerReloading, page: true)
                : error != null
                ? SourceMessage(
                    error,
                    retry: () {
                      if (!_busy && _canStart()) {
                        _reloadInstalled(
                          _registry,
                          _generation,
                          _reviewSession(),
                        );
                      }
                    },
                  )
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
    final message =
        error ??
        (index != null && index.partial
            ? s.sourceInstallPartial(_pin?.name ?? _origin?.host ?? index.name)
            : null);
    final repoDeps = index == null
        ? const <String>{}
        : collectRepositoryDependencyIds(index.sources);
    final browsable = index == null
        ? const <WasmRepoEntry>[]
        : index.sources
              .where(
                (entry) => !isProviderOnlyEntry(
                  entry,
                  installedExtractorOnly:
                      _registry.find(entry.id)?.source.extractorOnly ?? false,
                  dependencyIds: repoDeps,
                ),
              )
              .toList(growable: false);
    final visible = browsable
        .where((entry) => _registry.allows(entry.requiresAdultAccess))
        .toList(growable: false);
    final hiddenAdult = browsable.length - visible.length;

    return Scaffold(
      appBar: title,
      bottomNavigationBar: _busy || message != null
          ? SafeArea(
              top: false,
              child: _busy
                  ? SourceInstallProgress(_progress?.call(s) ?? s.loading)
                  : SourceInstallError(
                      message!,
                      retry: error == null ? _loadRepository : _retry,
                      action: _retry == _loadRepository && _origin != null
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
                    if (_origin != null ||
                        _index != null ||
                        _local != null ||
                        _error != null) {
                      setState(() {
                        _index = null;
                        _origin = null;
                        _pin = null;
                        _clearLocal();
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
                ] else if (_local case final preview?
                    when _localSession?.call() != true ||
                        !identical(
                          _localPrevious,
                          _registry.find(preview.id),
                        )) ...[
                  SourceMessage(
                    s.sourceRecoveryUnavailable,
                    retry: _busy ? null : _pickLocalWasm,
                  ),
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
                            autocorrect: false,
                            enableSuggestions: false,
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
