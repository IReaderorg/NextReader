import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';
import 'package:omnira/design/controls.dart' hide notify;
import 'package:omnira/design/motion.dart' show LoadingSpinner;
import 'package:omnira/design/navigation.dart' show SectionHeader;
import 'package:omnira/design/theme.dart';

import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../domain/registry.dart';
import '../domain/repositories/directory.dart';
import '../domain/repositories/releases.dart';
import '../domain/repositories/updates.dart';
import '../domain/source.dart';
import '../domain/wasm_backend.dart';
import '../repositories.dart';
import '../source_services.dart';
import 'add_source_page.dart';
import 'repositories/release_policy.dart';
import 'repositories/release_review.dart';
import 'shared.dart';
import 'source_badge.dart';
import 'source_install_controls.dart';
import 'source_install_navigation.dart';
import 'source_list_filters.dart';
import 'source_package_tile.dart';

final class AvailableSourceItem {
  const AvailableSourceItem({
    required this.entry,
    required this.repository,
    required this.index,
  });

  final WasmRepoEntry entry;
  final RepositoryPin repository;
  final WasmRepoIndex index;

  // Only a host-identified child can stand in for a separately saved pin.
  // Keep the selected row whole. Receipts and grants never move between pins.
  bool _matchesChild(AvailableSourceItem child) {
    final other = child.entry;
    final a = entry.release;
    final b = other.release;
    if (a == null ||
        b == null ||
        a.repository != repository.url ||
        b.repository != child.repository.url ||
        index.review?.channel != child.index.review?.channel ||
        a.signed != b.signed ||
        a.channel != b.channel ||
        a.held != b.held ||
        a.size != b.size ||
        a.maintenance != b.maintenance ||
        a.changelog != b.changelog ||
        !listEquals(a.dependencies, b.dependencies) ||
        !listEquals(a.replacements, b.replacements) ||
        entry.sha256.isEmpty ||
        entry.sha256 != other.sha256 ||
        entry.version != other.version ||
        entry.abi != other.abi ||
        entry.name != other.name ||
        entry.language != other.language ||
        entry.description != other.description ||
        entry.adult != other.adult ||
        !listEquals(entry.supportedTypes, other.supportedTypes) ||
        !listEquals(entry.origins, other.origins) ||
        !listEquals(entry.coverOrigins, other.coverOrigins)) {
      return false;
    }
    // Retained metadata has no artwork, eligibility or authorization plan.
    if (entry.cachedOnly || other.cachedOnly) return true;
    if (a.compatible != b.compatible ||
        !listEquals(a.screenshots, b.screenshots) ||
        entry.iconUrl != other.iconUrl ||
        entry.dependencyPlan.length != other.dependencyPlan.length) {
      return false;
    }
    for (final (i, member) in entry.dependencyPlan.indexed) {
      final match = other.dependencyPlan[i];
      if (member.id != match.id ||
          member.name != match.name ||
          member.lang != match.lang ||
          member.channel != match.channel ||
          member.sha256 != match.sha256 ||
          member.version != match.version ||
          member.abi != match.abi ||
          member.minVersion != match.minVersion ||
          member.maxVersion != match.maxVersion ||
          member.installedVersion != match.installedVersion ||
          member.size != match.size ||
          member.action != match.action ||
          member.nsfw != match.nsfw ||
          !listEquals(member.requiredBy, match.requiredBy) ||
          !listEquals(member.origins, match.origins) ||
          !listEquals(member.coverOrigins, match.coverOrigins)) {
        return false;
      }
    }
    return true;
  }
}

/// IReader-style "Available" tab listing remote `.wasm` sources aggregated from
/// the user's saved repositories, with search, language grouping, update
/// detection, and one-tap install (preserving SHA-256 + origin approval).
/// Zero hardcoded repositories or sources are bundled.
class AvailableSourcesView extends StatefulWidget {
  const AvailableSourcesView({
    super.key,
    this.directory,
    this.registry,
    this.backend,
    this.searchQuery = '',
    this.refreshSignal = 0,
    this.initialCatalog,
    this.onCatalogChanged,
    this.onClearSearch,
    this.onSave,
  });

  final RepositoryDirectory? directory;
  final SourceRegistry? registry;
  final WasmSourceBackend? backend;
  final String searchQuery;
  final int refreshSignal;
  final List<AvailableSourceItem>? initialCatalog;
  final ValueChanged<List<AvailableSourceItem>?>? onCatalogChanged;
  final VoidCallback? onClearSearch;
  final SaveSelection? onSave;

  @override
  State<AvailableSourcesView> createState() => _AvailableSourcesViewState();
}

typedef _AvailableRows = ({
  Record key,
  Set<String> languages,
  int hidden,
  List<AvailableSourceItem> updates,
  List<Object> rows,
});

class _AvailableSourcesViewState extends State<AvailableSourcesView> {
  RepositoryDirectory get _directory => widget.directory ?? sourceRepositories;
  SourceRegistry get _registry => widget.registry ?? sourceRegistry;
  WasmSourceBackend get _backend =>
      widget.backend ??
      switch (_registry.repository) {
        final WasmSourceBackend backend => backend,
        _ => wasmBackend,
      };

  List<AvailableSourceItem> _items = const [];
  SourceListFilters _filters = const SourceListFilters();
  List<({RepositoryPin pin, SourceIssue issue})> _warnings = const [];
  int _generation = 0;
  bool _reviewed = false;
  bool _directoryFailed = false;
  SourceInstallIssue? _updateIssue;
  bool _loading = true;
  AvailableSourceItem? _installing;
  AvailableSourceItem? _removing;
  AvailableSourceItem? _failed;
  // A failed receipt stays blocked even when a different package is handled.
  final _rejected = <AvailableSourceItem, SourceInstallIssue>{};
  String Function(AppStrings)? _progress;
  bool get _busy => _progress != null || _loading || _removing != null;

  @override
  void initState() {
    super.initState();
    _load(restore: true);
  }

  @override
  void didUpdateWidget(covariant AvailableSourcesView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.registry, widget.registry) ||
        !identical(oldWidget.directory, widget.directory) ||
        !identical(oldWidget.backend, widget.backend)) {
      _installing = null;
      _removing = null;
      _items = const [];
      _filters = const SourceListFilters();
      _load();
    } else if (oldWidget.refreshSignal != widget.refreshSignal) {
      if (_updateIssue == SourceInstallIssue.reload) {
        _retryReload();
      } else {
        _load();
      }
    }
  }

  bool Function() _sameOwner() {
    final registry = _registry;
    final directory = _directory;
    final backend = _backend;
    return () =>
        mounted &&
        identical(registry, _registry) &&
        identical(directory, _directory) &&
        identical(backend, _backend);
  }

  bool Function() _currentReview() {
    final generation = _generation;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final route = ModalRoute.of(context);
    return () =>
        mounted &&
        generation == _generation &&
        route?.isCurrent == true &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session;
  }

  bool _needsRefresh(SourceInstallIssue? issue) =>
      issue == SourceInstallIssue.mismatch ||
      issue == SourceInstallIssue.releaseIntegrity ||
      issue == SourceInstallIssue.releaseExpired ||
      issue == SourceInstallIssue.changed ||
      issue == SourceInstallIssue.package;

  bool _canUse(AvailableSourceItem item, {bool reviewOnly = false}) =>
      !item.entry.cachedOnly &&
      (reviewOnly || !_rejected.containsKey(item)) &&
      _directory.active(item.repository) &&
      !_warnings.any((warning) => identical(warning.pin, item.repository));

  Future<List<AvailableSourceItem>> _distinct(
    List<AvailableSourceItem> rows,
    Set<RepositoryPin> failed,
    bool Function() active,
  ) async {
    if (_directory.pins.length < 2) return rows;
    final enabled = {
      for (final pin in _directory.pins)
        if (pin.enabled) pin.url.toString(): pin,
    };
    final groups = <(RepositoryPin, String), AvailableSourceItem>{};
    final overlapping = <RepositoryPin>{};
    for (final item in rows) {
      final url = item.entry.childIndexUrl;
      if (url == null) continue;
      final child = enabled[url];
      if (child == null ||
          identical(child, item.repository) ||
          !identical(
            enabled[item.repository.url.toString()],
            item.repository,
          )) {
        continue;
      }
      groups[(child, item.entry.id)] = item;
      overlapping
        ..add(item.repository)
        ..add(child);
    }
    if (groups.isEmpty) return rows;
    // Compare local configuration once per overlapping approved pin. A failed
    // policy read must never hide an explicit choice or prompt a remote retry.
    final Object store = _backend;
    final policies = <RepositoryPin, RepositoryPolicy>{};
    if (store is RepositoryPolicyStore) {
      for (final pin in overlapping) {
        if (!active()) return rows;
        if (!_directory.active(pin)) continue;
        try {
          policies[pin] = await store.repositoryPolicy(pin.url);
        } catch (_) {
          // No policy proof. Leave this pin's rows separate.
        }
      }
    }
    if (!active()) return rows;
    bool samePolicy(RepositoryPin a, RepositoryPin b) {
      if (store is! RepositoryPolicyStore) return true;
      final left = policies[a];
      final right = policies[b];
      return left != null &&
          right != null &&
          left.publicKey == right.publicKey &&
          left.channel == right.channel &&
          left.mirrorUrl == right.mirrorUrl &&
          listEquals(left.packages, right.packages);
    }

    bool unavailable(AvailableSourceItem item) =>
        item.entry.cachedOnly || failed.contains(item.repository);
    final priority = {for (final (i, pin) in _directory.pins.indexed) pin: i};
    final hidden = <AvailableSourceItem>{};
    for (final child in rows) {
      if (child.entry.childIndexUrl != null) continue;
      final url = child.repository.url;
      final group = groups[(child.repository, child.entry.id)];
      if (group == null ||
          !priority.containsKey(group.repository) ||
          !priority.containsKey(child.repository) ||
          !samePolicy(group.repository, child.repository) ||
          !group._matchesChild(child)) {
        continue;
      }
      final owner = _registry.find(child.entry.id)?.repository;
      final preferChild = unavailable(group) != unavailable(child)
          ? unavailable(group)
          : priority[child.repository]! < priority[group.repository]!;
      final useChild =
          owner == url || (owner != group.repository.url && preferChild);
      hidden.add(useChild ? group : child);
    }
    return hidden.isEmpty
        ? rows
        : rows.where((item) => !hidden.contains(item)).toList(growable: false);
  }

  void _publishCatalog() {
    if (!_reviewed ||
        _warnings.isNotEmpty ||
        _rejected.isNotEmpty ||
        _needsRefresh(_updateIssue) ||
        _updateIssue == SourceInstallIssue.reload) {
      return;
    }
    widget.onCatalogChanged?.call(
      _items
          .where(
            (item) =>
                _directory.active(item.repository) &&
                _registry.allows(item.entry.requiresAdultAccess),
          )
          .toList(growable: false),
    );
  }

  Future<void> _refresh({
    RepositoryPin? reviewedPin,
    List<AvailableSourceItem>? fallback,
    bool force = true,
  }) async {
    if (_busy || _updateIssue == SourceInstallIssue.reload) return;
    final pins = _directory.pins.where((pin) => pin.enabled).toList();
    if (pins.isEmpty) return;
    final generation = _generation;
    final active = _currentReview();
    if (!active()) return;
    final previous = fallback ?? _items;
    if (reviewedPin != null) {
      if (!identical(pins.singleOrNull, reviewedPin)) return;
    } else if (pins.any((pin) => pin.checkedAt == null) ||
        previous.any((item) => item.entry.release == null)) {
      // Saved addresses have not necessarily been contacted. Legacy listings
      // also lack a host review receipt binding the package to its repository.
      final s = context.l10n;
      final confirmed = await confirmReaderAction(
        context,
        s.sourceInstallRefresh,
        [
          s.repoReleaseContact,
          for (final pin in pins) [pin.name, pin.url.origin].join(' · '),
        ].join('\n'),
        action: s.refresh,
      );
      if (!confirmed || !active() || _busy) return;
    }
    widget.onCatalogChanged?.call(null);
    setState(() {
      _loading = true;
      _progress = (s) => s.sourceManagerRefreshing;
      _reviewed = false;
      _warnings = const [];
      _updateIssue = null;
      _failed = null;
      _items = const [];
    });
    final collected = <AvailableSourceItem>[];
    final warnings = <({RepositoryPin pin, SourceIssue issue})>[];
    try {
      for (final pin in pins) {
        if (!active()) return;
        if (!_directory.active(pin)) continue;
        try {
          final report = force
              ? await _directory.refresh(pin)
              : await _directory.loadCached(pin);
          if (!active()) return;
          if (force) {
            unawaited(
              syncRepositoryExtractors(
                backend: _backend,
                registry: _registry,
                index: report.index,
                repository: report.pin.url,
                active: _sameOwner(),
              ),
            );
          }
          for (final entry in report.index.current) {
            collected.add(
              AvailableSourceItem(
                entry: entry,
                repository: report.pin,
                index: report.index,
              ),
            );
          }
        } catch (error) {
          warnings.add((pin: pin, issue: SourceFailure.reason(error)));
        }
      }
      if (!active()) return;
      final failed = {for (final warning in warnings) warning.pin};
      if (failed.isNotEmpty) {
        // Keep previously reviewed names useful during an outage. Only a
        // fresh index may offer installs, artwork or updates for that pin.
        collected.addAll(
          previous.where(
            (item) =>
                failed.contains(item.repository) &&
                _directory.active(item.repository) &&
                _registry.allows(item.entry.requiresAdultAccess),
          ),
        );
      }
      final items = await _distinct(collected, failed, active);
      if (!active()) return;
      setState(() {
        _items = items;
        _warnings = warnings;
        // Retained names from failed pins are still read-only via _warnings.
        _rejected.clear();
        _reviewed = true;
      });
      _publishCatalog();
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _progress = null;
          _loading = false;
        });
      }
    }
  }

  Future<void> _load({bool restore = false}) async {
    final generation = ++_generation;
    final previous = _items;
    if (mounted) {
      setState(() {
        _loading = true;
        _items = const [];
        _reviewed = false;
        _warnings = const [];
        _directoryFailed = false;
        _rejected.clear();
        _updateIssue = null;
        _failed = null;
        if (_installing == null) _progress = null;
      });
    }
    try {
      await _registry.load();
      if (!mounted || generation != _generation) return;
      // The legacy pin sync is best effort. Surface directory read failures
      // here instead of treating unavailable pins as a new empty directory.
      await _directory.load();
      if (!mounted || generation != _generation) return;
      if (widget.directory == null && identical(_registry, sourceRegistry)) {
        await syncInstalledRepositories();
      }
      if (!mounted || generation != _generation) return;
      final catalog = restore ? widget.initialCatalog : null;
      if (!restore || _directory.pins.isEmpty) {
        // No reviewed index is different from a reviewed empty catalog.
        widget.onCatalogChanged?.call(null);
      }
      final restored =
          catalog != null &&
          _directory.pins.any((pin) => pin.enabled) &&
          catalog.every((item) => _directory.active(item.repository));
      setState(() {
        if (restored) {
          _items = List.unmodifiable(catalog);
          _reviewed = true;
        }
        _loading = false;
      });
      final enabled = _directory.pins.where((pin) => pin.enabled).toList();
      if (!restored && enabled.isNotEmpty) {
        if (enabled.every((pin) => pin.checkedAt != null)) {
          await _refresh(fallback: previous, force: !restore);
        } else if (!restore) {
          // A newly added repository: refresh immediately and auto-install its
          // extractor providers without making the user tap Review again.
          await _refresh(
            reviewedPin: enabled.length == 1 ? enabled.single : null,
            fallback: previous,
            force: true,
          );
        }
      }
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _directoryFailed = true;
        _loading = false;
      });
    }
  }

  Future<void> _policy(AvailableSourceItem item) async {
    final Object store = _backend;
    if (store is! RepositoryPolicyStore ||
        !_items.contains(item) ||
        !_canUse(item, reviewOnly: true)) {
      return;
    }
    final active = _currentReview();
    if (!active()) return;
    final changed = await editReleasePolicy(
      context,
      store: store,
      directory: _directory,
      registry: _registry,
      url: item.repository.url,
      entry: item.entry,
    );
    if (changed && active()) await _load();
  }

  Future<void> _install(
    AvailableSourceItem item, {
    required InstalledSource? expected,
    required bool canInstall,
  }) async {
    final entry = item.entry;
    final current = _currentReview();
    if (_busy || _updateIssue == SourceInstallIssue.reload || !current()) {
      return;
    }
    if (!_items.contains(item) ||
        !_canUse(item, reviewOnly: !canInstall) ||
        !identical(expected, _registry.find(entry.id))) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    if (!_registry.allows(entry.requiresAdultAccess)) return;
    if (entry.abi != supportedWasmAbi && entry.release == null) {
      notify(
        context,
        context.l10n.sourceInstallAbi(entry.name, entry.abi, supportedWasmAbi),
      );
      return;
    }
    bool active() =>
        current() &&
        _directory.active(item.repository) &&
        _registry.allows(entry.requiresAdultAccess) &&
        identical(expected, _registry.find(entry.id));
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
            ? () => _policy(item)
            : null,
      );
      return;
    }
    if (entry.release == null && !await confirmSourceInstall(context, entry)) {
      return;
    }
    if (!mounted || !current() || _busy) return;
    if (!active()) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    await _apply([item], active);
  }

  Future<void> _updateAll(
    List<AvailableSourceItem> updates,
    List<InstalledSource> snapshot,
  ) async {
    if (updates.isEmpty || _busy || _updateIssue == SourceInstallIssue.reload) {
      return;
    }
    final current = _currentReview();
    if (!current()) return;
    if (!identical(snapshot, _registry.entries) ||
        updates.any((item) => !_canUse(item))) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    final query = widget.searchQuery;
    final filters = _filters;
    final previous = {
      for (final item in updates) item.entry: _registry.find(item.entry.id),
    };
    var reviewed = snapshot;
    bool active() {
      if (!current() ||
          widget.searchQuery != query ||
          !identical(filters, _filters)) {
        return false;
      }
      // The registry publishes immutable lists. Compare all reviewed
      // installations only when the snapshot changes during a batch.
      final next = _registry.entries;
      if (identical(reviewed, next)) return true;
      for (final e in previous.entries) {
        // _apply skips hidden legacy entries. Check them again on unlock.
        if (e.key.release == null &&
            !_registry.allows(e.key.requiresAdultAccess)) {
          continue;
        }
        if (!identical(e.value, _registry.find(e.key.id))) return false;
      }
      reviewed = next;
      return true;
    }

    final legacy = [
      for (final item in updates)
        if (item.entry.release == null) item.entry,
    ];
    if (legacy.isNotEmpty && !await confirmSourceUpdates(context, legacy)) {
      return;
    }
    if (!mounted || !current() || _busy) return;
    if (!active()) {
      notify(context, context.l10n.sourceRecoveryUnavailable);
      return;
    }
    await _apply(updates, active);
  }

  Map<RepositoryPin, Set<String>> _dependencyIdsByRepo() {
    final grouped = <RepositoryPin, List<WasmRepoEntry>>{};
    for (final item in _items) {
      grouped.putIfAbsent(item.repository, () => []).add(item.entry);
    }
    return {
      for (final pair in grouped.entries)
        pair.key: collectRepositoryDependencyIds(pair.value),
    };
  }

  bool _isInstalledCurrent(Uri repositoryUrl, WasmRepoEntry entry) {
    final existing = _registry.find(entry.id);
    return existing != null &&
        existing.repository == repositoryUrl &&
        existing.source.version >= entry.version &&
        (entry.sha256.isEmpty || existing.source.sha256 == entry.sha256);
  }

  Future<void> _apply(
    List<AvailableSourceItem> items,
    bool Function() active,
  ) async {
    final batch = items.length > 1;
    final generation = _generation;
    final registry = _registry;
    final backend = _backend;
    final current = _currentReview();
    final sameOwner = _sameOwner();
    final depsByRepo = _dependencyIdsByRepo();
    Source? receipt;
    var updated = 0;
    SourceInstallIssue? issue;
    final rejected = <AvailableSourceItem, SourceInstallIssue>{};
    // A tab switch can dispose this view before a late integrity failure.
    // Do not let a new view restore the pending receipt during that gap.
    widget.onCatalogChanged?.call(null);
    setState(() {
      _updateIssue = null;
      _failed = null;
    });
    try {
      for (final (index, item) in items.indexed) {
        if (!active()) {
          issue ??= SourceInstallIssue.changed;
          break;
        }
        final entry = item.entry;
        // A privacy lock or repository refresh can occur while approval is
        // open, or while another package in this batch is being installed.
        if (!_registry.allows(entry.requiresAdultAccess)) {
          issue ??= SourceInstallIssue.locked;
          continue;
        }
        if (!_directory.active(item.repository) || !entry.installable) {
          issue ??= SourceInstallIssue.changed;
          continue;
        }
        final updating = _registry.find(entry.id) != null;
        setState(() {
          _installing = item;
          _progress = (s) => batch
              ? s.sourceManagerUpdatingStep(index + 1, items.length)
              : updating
              ? s.sourceManagerUpdating
              : s.sourceManagerInstalling;
        });
        final repoDeps = depsByRepo[item.repository] ?? const <String>{};
        final siblings = _items
            .where((other) => identical(other.repository, item.repository))
            .map((other) => other.entry);
        final companions = companionProvidersFor(
          entry,
          siblings,
          dependencyIds: repoDeps,
          isProvider: (candidate) => isProviderOnlyEntry(
            candidate,
            installedExtractorOnly:
                _registry.find(candidate.id)?.source.extractorOnly ?? false,
            dependencyIds: repoDeps,
          ),
          isAlreadyCurrent: (candidate) =>
              _isInstalledCurrent(item.repository.url, candidate),
        );
        try {
          for (final dep in companions.before) {
            if (!active() || !_registry.allows(dep.requiresAdultAccess)) break;
            await backend.installFromRepo(
              dep,
              approvedOrigins: dep.origins,
              coverOrigins: dep.coverOrigins,
              repository: item.repository.url,
            );
          }
          final installed = await backend.installFromRepo(
            entry,
            approvedOrigins: entry.origins,
            coverOrigins: entry.coverOrigins,
            repository: item.repository.url,
          );
          for (final provider in companions.after) {
            if (!active() || !_registry.allows(provider.requiresAdultAccess)) {
              break;
            }
            try {
              await backend.installFromRepo(
                provider,
                approvedOrigins: provider.origins,
                coverOrigins: provider.coverOrigins,
                repository: item.repository.url,
              );
            } catch (_) {
              // Optional companion providers must never block the main source.
            }
          }
          if (!batch) receipt = installed;
          updated++;
        } catch (error) {
          final failure = SourceInstallIssue.from(error);
          if (_needsRefresh(failure)) {
            rejected[item] = failure;
          } else {
            issue ??= failure;
          }
        }
      }
      if (updated > 0) {
        if (sameOwner()) {
          setState(() => _progress = (s) => s.sourceManagerReloading);
        }
        try {
          // A completed write must reload its own registry after dismissal.
          await registry.reload();
        } catch (_) {
          issue = SourceInstallIssue.reload;
        }
      }
    } finally {
      if (sameOwner()) {
        setState(() {
          _installing = null;
          _progress = null;
          if (generation == _generation) _rejected.addAll(rejected);
          if (generation == _generation || issue == SourceInstallIssue.reload) {
            _updateIssue = issue;
            _failed = !batch && issue != null ? items.single : null;
          }
        });
      }
    }
    if (!mounted || !current()) return;
    _publishCatalog();
    if (batch) {
      notify(context, context.l10n.sourceInstallUpdated(updated, items.length));
    } else if (issue == null && receipt != null) {
      final item = items.single;
      final allowed = _registry.allows(item.entry.requiresAdultAccess);
      if (allowed &&
          _directory.active(item.repository) &&
          await offerInstalledBrowse(
            context,
            registry: _registry,
            receipt: receipt,
            repository: item.repository.url,
            onSave: widget.onSave,
          )) {
        return;
      }
      if (!mounted || !current()) return;
      final s = context.l10n;
      notify(
        context,
        _registry.allows(item.entry.requiresAdultAccess)
            ? s.sourceInstallSuccess(item.entry.name)
            : s.sourceReportInstalled,
      );
    }
  }

  Future<void> _retryReload() async {
    if (_busy || _updateIssue != SourceInstallIssue.reload) return;
    final generation = _generation;
    final current = _currentReview();
    setState(() => _loading = true);
    try {
      await _registry.reload();
      if (mounted && generation == _generation) {
        _updateIssue = null;
        _failed = null;
        if (current()) _publishCatalog();
      }
    } catch (_) {
      // Keep the read-only retry. Reinstalling could repeat a committed write.
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _openRepositories() async {
    final active = _currentReview();
    if (!active() || _busy) return;
    final before = _directory.pins;
    await showRepositories(context, onSave: widget.onSave);
    if (active() && !identical(before, _directory.pins)) await _load();
  }

  Future<void> _remove(AvailableSourceItem row, InstalledSource item) async {
    if (_busy ||
        item.repository != row.repository.url ||
        !_canUse(row, reviewOnly: true)) {
      return;
    }
    final current = _currentReview();
    setState(() => _removing = row);
    try {
      await changeInstalledSource(
        context,
        item,
        SourceRowAction.remove,
        registry: _registry,
        active: () =>
            current() &&
            identical(_removing, row) &&
            _canUse(row, reviewOnly: true) &&
            _registry.allows(row.entry.requiresAdultAccess),
      );
    } finally {
      if (mounted && identical(_removing, row)) {
        setState(() => _removing = null);
      }
    }
  }

  // The enabled and stale sets come from the pin and warning snapshots.
  // Cache one projection only. Row actions and batch checks remain live.
  _AvailableRows? _rows;

  _AvailableRows _visibleRows(
    AppStrings s,
    String query,
    Set<RepositoryPin> enabledPins,
    Set<RepositoryPin> stalePins,
  ) {
    final key = (
      s,
      _registry.entries,
      _registry.allows(true),
      _directory.pins,
      _items,
      _warnings,
      _filters,
      query,
    );
    final cached = _rows;
    if (cached != null && cached.key == key) return cached;

    final languages = <String>{};
    var hidden = 0;
    final updates = <AvailableSourceItem>[];
    final byLanguage = <String, List<AvailableSourceItem>>{};
    final depsByRepo = _dependencyIdsByRepo();
    for (final item in _items) {
      if (!enabledPins.contains(item.repository)) continue;
      final entry = item.entry;
      final current = _registry.find(entry.id);
      final repoDeps = depsByRepo[item.repository] ?? const <String>{};
      if (isProviderOnlyEntry(
        entry,
        installedExtractorOnly: current?.source.extractorOnly ?? false,
        dependencyIds: repoDeps,
      )) {
        continue;
      }
      if (!_registry.allows(entry.requiresAdultAccess)) {
        hidden++;
        continue;
      }
      languages.add(entry.language);
      if (query.isNotEmpty &&
          !entry.name.toLowerCase().contains(query) &&
          !entry.language.toLowerCase().contains(query) &&
          !entry.id.toLowerCase().contains(query)) {
        continue;
      }
      final update =
          !stalePins.contains(item.repository) &&
          FindRepositoryUpdates.eligible(item.repository.url, entry, current);
      // A conflicting package from a different repository is neither
      // this installation nor a new install. Keep it reviewable in All.
      final status = current == null
          ? SourceListStatus.notInstalled
          : current.repository != item.repository.url
          ? null
          : update
          ? SourceListStatus.update
          : SourceListStatus.installed;
      if (!_filters.matches(entry.supportedTypes, entry.language, status)) {
        continue;
      }
      if (update) {
        updates.add(item);
        continue;
      }
      byLanguage
          .putIfAbsent(s.sourceInstallLanguage(entry.language), () => [])
          .add(item);
    }
    final langKeys = byLanguage.keys.toList()..sort();
    final rows = <Object>[
      for (final lang in langKeys) ...[
        (lang, byLanguage[lang]!.length),
        ...byLanguage[lang]!,
      ],
    ];
    return _rows = (
      key: key,
      languages: languages,
      hidden: hidden,
      updates: updates,
      rows: rows,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = context.l10n;
    final colors = theme.colorScheme;
    final query = widget.searchQuery.trim().toLowerCase();

    return StreamBuilder<void>(
      stream: _registry.changes,
      builder: (context, _) {
        if (_updateIssue == SourceInstallIssue.reload) {
          return Center(
            child: SingleChildScrollView(
              child: _loading
                  ? SourceInstallProgress(s.sourceManagerReloading, page: true)
                  : SourceMessage(
                      s.sourceInstallReloadFailed,
                      retry: _retryReload,
                    ),
            ),
          );
        }
        final snapshot = _registry.entries;
        final enabledPins = {
          for (final pin in _directory.pins)
            if (pin.enabled) pin,
        };
        final stalePins = {for (final warning in _warnings) warning.pin};
        final partialPins = {
          for (final pin in enabledPins)
            if (_reviewed && pin.partial && !stalePins.contains(pin)) pin,
        };
        final data = _visibleRows(s, query, enabledPins, stalePins);
        final languages = data.languages;
        final updates = data.updates;
        final hidden = data.hidden;
        final batch = _rejected.isEmpty
            ? updates
            : updates.where((item) => !_rejected.containsKey(item)).toList();

        Widget row(AvailableSourceItem item) {
          final entry = item.entry;
          final current = _registry.find(entry.id);
          final stale = entry.cachedOnly || stalePins.contains(item.repository);
          final hasUpdate =
              !stale &&
              FindRepositoryUpdates.eligible(
                item.repository.url,
                entry,
                current,
              );
          final isInstalled =
              current != null &&
              current.repository == item.repository.url &&
              !hasUpdate;
          final role =
              current != null &&
                  isInstalled &&
                  entry.sha256.isNotEmpty &&
                  current.source.sha256 == entry.sha256
              ? sourceRoleLabel(s, current.source)
              : null;
          final otherRepository =
              current != null && current.repository != item.repository.url;
          final reviewOnly =
              entry.release != null &&
              (isInstalled || otherRepository || !entry.installable);
          final busy =
              identical(_installing, item) || identical(_removing, item);
          final issue =
              _rejected[item] ??
              (identical(_failed, item) ? _updateIssue : null);
          final needsRefresh = _needsRefresh(issue);
          final canRetry =
              issue == SourceInstallIssue.network ||
              issue == SourceInstallIssue.timeout ||
              issue == SourceInstallIssue.repositoryBusy;
          final VoidCallback? review =
              _busy ||
                  stale ||
                  ((isInstalled || otherRepository) && !reviewOnly)
              ? null
              : needsRefresh && !reviewOnly
              ? _refresh
              : () =>
                    _install(item, expected: current, canInstall: !reviewOnly);
          final Widget? action;
          if (busy) {
            action = const SizedBox.square(
              dimension: 24,
              child: LoadingSpinner(strokeWidth: 2.2),
            );
          } else if (stale) {
            action = IconButton(
              tooltip: s.tryAgain,
              onPressed: _busy ? null : _refresh,
              icon: const Icon(Icons.refresh_rounded),
            );
          } else if (reviewOnly) {
            action = IconButton(
              tooltip: s.repoReleasePackage,
              icon: const Icon(Icons.info_outline_rounded),
              onPressed: review,
            );
          } else if (otherRepository) {
            action = null;
          } else if (isInstalled) {
            action = null;
          } else {
            final label = needsRefresh
                ? s.refresh
                : canRetry
                ? s.tryAgain
                : hasUpdate
                ? s.update
                : s.install;
            action = FilledButton.tonal(
              onPressed: review,
              style: FilledButton.styleFrom(
                minimumSize: const Size.square(Space.target),
                padding: const EdgeInsets.symmetric(horizontal: Space.md),
              ),
              child: Text(label),
            );
          }
          return SourcePackageTile(
            leading: stale || needsRefresh
                ? SourceBadge(entry.name)
                : SourceBadge.repository(
                    _registry,
                    _backend,
                    item.repository.url,
                    entry,
                    active: () => !_loading && _canUse(item),
                  ),
            title: Row(
              children: [
                Flexible(
                  child: MetadataLabel(
                    entry.name,
                    maxLines: 2,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (isInstalled) ...[
                  const SizedBox(width: Space.sm),
                  Icon(
                    Icons.check_circle_rounded,
                    size: 16,
                    color: colors.primary,
                  ),
                ],
              ],
            ),
            subtitle: Wrap(
              spacing: Space.sm,
              runSpacing: Space.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(item.repository.name, style: theme.textTheme.labelSmall),
                if (stale)
                  Text(
                    s.sourceHealthUnavailable,
                    style: theme.textTheme.labelSmall,
                  ),
                if (isInstalled)
                  Text(
                    s.installed,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: colors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (otherRepository)
                  Text(
                    s.safeSourceOriginReplacement,
                    style: theme.textTheme.labelSmall,
                  ),
                if (current != null && isInstalled && !current.enabled)
                  Text(s.disabled, style: theme.textTheme.labelSmall),
                if (issue != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      issue.label(s),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.error,
                      ),
                    ),
                  ),
                if (role != null) Text(role, style: theme.textTheme.labelSmall),
                if (sourceTypesLabel(s, entry.supportedTypes) case final types?)
                  Text(types, style: theme.textTheme.labelSmall),
                if (entry.release case final release?)
                  Text(
                    releaseSummary(s, release),
                    style: theme.textTheme.labelSmall,
                  ),
                ...sourcePackageLabels(context, entry.language, entry.version),
              ],
            ),
            action: current != null && !otherRepository && !busy && !stale
                ? Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      ?action,
                      IconButton(
                        tooltip: s.sourceHubRemove,
                        onPressed: _busy ? null : () => _remove(item, current),
                        icon: const Icon(Icons.delete_outline_rounded),
                      ),
                    ],
                  )
                : action,
            onTap: review,
          );
        }

        final reviewPin = !_reviewed && !_directoryFailed && !_loading
            ? enabledPins.singleOrNull
            : null;
        final toolbar = Wrap(
          spacing: Space.sm,
          runSpacing: Space.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_reviewed && (languages.isNotEmpty || _filters.active))
              SourceFilterButton(
                registry: _registry,
                value: _filters,
                languages: languages,
                onChanged: _busy
                    ? null
                    : (value) => setState(() => _filters = value),
              ),
            if (reviewPin == null &&
                (_directoryFailed || enabledPins.isNotEmpty))
              Tooltip(
                message: s.sourceInstallRefresh,
                child: FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : _directoryFailed
                      ? _load
                      : _refresh,
                  icon: const Icon(Icons.refresh_rounded),
                  label: Text(
                    _directoryFailed ? s.tryAgain : s.sourceInstallRefresh,
                  ),
                ),
              ),
          ],
        );

        if (_loading && _items.isEmpty) {
          return Center(
            child: SingleChildScrollView(
              child: SourceInstallProgress(
                _progress?.call(s) ?? s.loading,
                page: true,
              ),
            ),
          );
        }

        if (_directory.pins.isEmpty && !_directoryFailed) {
          return EmptyPanel(
            title: s.sourceInstallEmpty,
            message: s.sourceInstallEmptyHelp,
            icon: Icons.extension_outlined,
            action: Wrap(
              spacing: Space.sm,
              runSpacing: Space.sm,
              alignment: WrapAlignment.center,
              children: [
                ...sourceSetupActions(
                  context,
                  registry: _registry,
                  backend: _backend,
                  directory: _directory,
                  onSave: widget.onSave,
                  ownerActive: _sameOwner(),
                  onRepositoryAdded: _load,
                  enabled: !_busy,
                  includeFile: false,
                ),
              ],
            ),
          );
        }

        final rows = <Object>[
          if (toolbar.children.isNotEmpty)
            Padding(padding: const EdgeInsets.only(bottom: 10), child: toolbar),
          for (final warning in [
            if (_directoryFailed) s.sourceInstallDirectoryFailed,
            if (_failed == null && _updateIssue != null) _updateIssue!.label(s),
            for (final warning in _warnings)
              [
                s.sourceInstallWarning(warning.pin.name),
                warning.issue.label(s),
              ].join('\n'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: Space.sm),
              child: SourceInstallError(warning),
            ),
          for (final pin in partialPins)
            Padding(
              padding: const EdgeInsets.only(bottom: Space.sm),
              child: SourceInstallError(
                s.sourceInstallPartial(pin.name),
                retry: _busy ? null : _refresh,
              ),
            ),
          if (updates.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
              child: OverflowBar(
                alignment: MainAxisAlignment.spaceBetween,
                spacing: Space.sm,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      s.sourceInstallUpdates,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (batch.length > 1)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _updateAll(batch, snapshot),
                      child: Text(s.sourceInstallUpdateAll(batch.length)),
                    ),
                ],
              ),
            ),
            ...updates,
            const SizedBox(height: Space.sm),
          ],
          if (reviewPin != null)
            SourcePackageTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(
                reviewPin.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    reviewPin.url.hasQuery
                        ? reviewPin.url.origin
                        : reviewPin.url.toString(),
                    textDirection: TextDirection.ltr,
                  ),
                  Text(s.repoReleaseContact),
                ],
              ),
              action: FilledButton(
                onPressed: _busy
                    ? null
                    : () => _refresh(reviewedPin: reviewPin),
                child: Text(s.sourceInstallReview),
              ),
              onTap: null,
            ),
          if (!_reviewed &&
              !_directoryFailed &&
              !_loading &&
              reviewPin == null) ...[
            if (enabledPins.isNotEmpty) Text(s.repositoryRefreshHint),
            for (final pin in _directory.pins)
              ListTile(
                leading: Icon(
                  pin.enabled ? Icons.dns_outlined : Icons.pause_circle_outline,
                ),
                title: Text(pin.name),
                subtitle: Text(pin.enabled ? pin.url.origin : s.disabled),
                onTap: _openRepositories,
              ),
          ],
          if (_reviewed && hidden > 0)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Space.sm),
              child: Text(s.sourceInstallHidden(hidden)),
            ),
          if (_reviewed &&
              data.rows.isEmpty &&
              updates.isEmpty &&
              !_loading &&
              !_directoryFailed &&
              (_warnings.isEmpty || _filters.active) &&
              (partialPins.isEmpty || _filters.active || query.isNotEmpty) &&
              (hidden == 0 || languages.isNotEmpty || _filters.active)) ...[
            SourceListEmpty(
              _filters.active
                  ? s.noMatchesFound
                  : query.isEmpty
                  ? s.sourceInstallNoSources
                  : s.sourceInstallNoMatches(widget.searchQuery.trim()),
            ),
            if (_filters.active ||
                query.isNotEmpty && widget.onClearSearch != null)
              Center(
                child: TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () {
                          setState(() => _filters = const SourceListFilters());
                          if (query.isNotEmpty) widget.onClearSearch?.call();
                        },
                  icon: const Icon(Icons.clear_rounded),
                  label: Text(_filters.active ? s.clearFilters : s.clearSearch),
                ),
              ),
          ],
        ];
        final list = RefreshIndicator(
          onRefresh: _directoryFailed ? _load : _refresh,
          child: ListView.builder(
            key: const PageStorageKey('available-sources'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, Space.section),
            itemCount: rows.length + data.rows.length,
            itemBuilder: (_, i) {
              final item = i < rows.length
                  ? rows[i]
                  : data.rows[i - rows.length];
              if (item is AvailableSourceItem) return row(item);
              if (item is Widget) return item;
              final (label, count) = item as (String, int);
              return SectionHeader(label, count: count, color: colors.primary);
            },
          ),
        );
        return Column(
          children: [
            if (_progress case final message?)
              SourceInstallProgress(message(s)),
            Expanded(child: list),
          ],
        );
      },
    );
  }
}
