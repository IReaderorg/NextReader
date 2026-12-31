import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart';
import '../../../design/chapter_list.dart';
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../community/community_services.dart';
import '../../community/presentation/community_controls.dart'
    show CommunityFeedback;
import '../../storage/storage_scope.dart';
import '../../security/security_controller.dart' show SecurityScope;
import '../domain/reading_rules.dart';
import '../domain/saved_translation.dart';
import '../domain/shared_translation.dart';
import 'shared_settings.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'catalog_translation.dart';
import 'editors.dart';
import 'saved_translations_page.dart';

part 'rule_book_picker.dart';
part 'rule_selection.dart';
part 'glossary_review.dart';

class TranslationSettingsPage extends StatefulWidget {
  const TranslationSettingsPage({
    super.key,
    required this.repository,
    this.savedRepository,
    this.shared,
    this.service,
    this.bookId,
    this.bookTitle,
  });
  final TranslationRepository repository;
  final SavedTranslationRepository? savedRepository;
  final SharedTranslations? shared;
  final TranslationService? service;
  final int? bookId;
  final String? bookTitle;

  @override
  State<TranslationSettingsPage> createState() => _SettingsState();
}

enum _GlossarySync { preparing, uploading }

class _SettingsState extends State<TranslationSettingsPage>
    with WidgetsBindingObserver {
  late Future<TranslationSettings> _settings = widget.repository.load();
  Future<int>? _queueCount;
  TranslationSettings? _changed;
  ModalRoute<dynamic>? _reviewRoute;
  int _reviewEpoch = 0;
  Object? _reviewOwner;

  Object _owner() => (
    AppServicesScope.maybeOf(context),
    SecurityScope.maybeOf(context),
    SecurityScope.maybeOf(context)?.coverSession,
    ReadingScope.maybeOf(context),
  );

  void _revokeReview() {
    if (_syncing == null) return;
    _reviewEpoch++;
    final dialog = _reviewRoute;
    _reviewRoute = null;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_syncing != null && _owner() != _reviewOwner) _revokeReview();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) _revokeReview();
  }

  @override
  void dispose() {
    _revokeReview();
    super.dispose();
  }

  @override
  void didUpdateWidget(TranslationSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.repository, oldWidget.repository)) {
      _settings = widget.repository.load();
      _changed = null;
    }
    if (!identical(widget.service, oldWidget.service) ||
        widget.bookId != oldWidget.bookId ||
        widget.bookTitle != oldWidget.bookTitle ||
        !identical(widget.repository, oldWidget.repository)) {
      _revokeReview();
      _queueCount = null;
    }
  }

  Future<int> _activeCount() async {
    final bookId = widget.bookId;
    final snapshot = await widget.service!.state();
    return snapshot
        .background(bookId: bookId)
        .where((task) => task.isActive)
        .length;
  }

  void _rulesChanged(TranslationSettings next) {
    if (!mounted || (_changed?.rules.revision ?? -1) > next.rules.revision) {
      return;
    }
    if (_syncing == _GlossarySync.preparing) _revokeReview();
    setState(() => _changed = next);
  }

  _GlossarySync? _syncing;
  bool _resetting = false;

  void _refresh() {
    if (mounted) {
      _revokeReview();
      setState(() {
        _changed = null;
        _settings = widget.repository.load();
      });
    }
  }

  Future<void> _reset() async {
    if (_resetting) return;
    final s = context.l10n;
    if (!await confirmReaderAction(
          context,
          s.readingRuleResetTitle,
          s.readingRuleResetHint,
          action: s.reset,
        ) ||
        !mounted) {
      return;
    }
    setState(() => _resetting = true);
    try {
      await widget.repository.reset();
      _refresh();
    } catch (error) {
      if (!mounted) return;
      if (error is RuleFailure && error.issue == RuleIssue.stale) {
        _refresh();
        notify(context, context.l10n.readingRuleStale);
      } else {
        notify(context, context.l10n.readingRuleResetFailed);
      }
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  Future<void> _syncGlossaries(ReadingRules rules) async {
    if (_syncing != null || ModalRoute.isCurrentOf(context) != true) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    final revision = rules.revision;
    final repository = widget.repository;
    final services = AppServicesScope.maybeOf(context);
    final community = services?.community ?? communityRepository;
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final session = security?.coverSession;
    final epoch = ++_reviewEpoch;
    final page = ModalRoute.of(context);
    bool private() =>
        security?.sealed == true ||
        security?.session.adultLocked == true ||
        reading?.incognito == true;
    if (private()) {
      notify(context, context.l10n.catalogTextPrivacy);
      return;
    }
    _reviewOwner = _owner();
    bool current() =>
        mounted &&
        epoch == _reviewEpoch &&
        page?.isActive == true &&
        identical(repository, widget.repository) &&
        _owner() == _reviewOwner &&
        !private();
    void watch(ModalRoute<dynamic> route) {
      if (!route.isActive) return;
      if (current()) {
        _reviewRoute = route;
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator?.removeRoute(route);
        });
      }
    }

    void privacyChanged() {
      if (private() || security?.coverSession != session) _revokeReview();
    }

    final privacy = Listenable.merge([security, reading])
      ..addListener(privacyChanged);
    WidgetsBinding.instance.addObserver(this);
    setState(() => _syncing = _GlossarySync.preparing);
    try {
      final config = await (services?.syncConfig ?? syncConfigStore).load();
      if (!mounted || !current() || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final s = context.l10n;
      final destination = config.authUrl;
      if (config.requiresReview || destination == null || destination.isEmpty) {
        notify(
          context,
          config.requiresReview ? s.syncConfigReview : s.cloudProjectHint,
        );
        return;
      }
      final Object owner = community;
      final reviewed = owner is ReviewedGlossarySync ? owner : null;
      final plan = await reviewed?.reviewReadingGlossary(
        revision: revision,
        configRevision: config.revision,
        approvedUrl: destination,
      );
      if (!mounted || !current() || page?.isCurrent != true) return;
      final labels = context.l10n;
      final Future<int> Function() upload;
      if (plan == null) {
        // Only a missing preview capability permits the older all-terms path.
        final count = rules.entries
            .where((r) => r.kind == RuleKind.glossary)
            .length;
        if (count == 0) {
          notify(context, labels.readingRuleEmptyGlossary);
          return;
        }
        final approved = await confirmReaderAction(
          context,
          labels.readingRuleSync,
          [
            labels.libraryCareGlossaryUpgrade,
            labels.readingRuleSyncConfirm(destination),
            labels.libraryCareGlossaryTotal(count),
          ].join('\n\n'),
          action: labels.libraryCareGlossaryUploadAll,
          onRoute: watch,
        );
        if (!approved) return;
        upload = () => community.syncReadingGlossary(
          revision: revision,
          configRevision: config.revision,
          approvedUrl: destination,
        );
      } else {
        if (plan.terms.isEmpty) {
          notify(context, labels.readingRuleEmptyGlossary);
          return;
        }
        final terms = List<GlossaryUploadTerm>.unmodifiable(plan.terms);
        final ids = terms.map((term) => term.id).toSet();
        if (plan.approval.isEmpty ||
            plan.account.trim().isEmpty ||
            terms.length > ReadingRules.maxRules ||
            ids.length != terms.length ||
            ids.any((id) => id.isEmpty)) {
          notify(context, labels.readingRuleSyncFailed);
          return;
        }
        final selection = await showDialog<List<String>>(
          context: context,
          builder: (dialog) {
            watch(ModalRoute.of(dialog)!);
            return _GlossaryReview(
              destination: destination,
              account: plan.account,
              terms: terms,
              current: current,
            );
          },
        );
        if (selection == null ||
            selection.isEmpty ||
            selection.length > ReadingRules.maxRules ||
            selection.toSet().length != selection.length ||
            !ids.containsAll(selection)) {
          return;
        }
        upload = () => reviewed!.uploadReviewedGlossary(
          revision: revision,
          configRevision: config.revision,
          approvedUrl: destination,
          approval: plan.approval,
          selected: selection,
        );
      }
      _reviewRoute = null;
      if (!mounted || !current() || page?.isCurrent != true) return;
      if ((_changed?.rules.revision ?? revision) != revision) {
        notify(context, context.l10n.readingRuleSyncStale);
        return;
      }
      setState(() => _syncing = _GlossarySync.uploading);
      final uploaded = await upload();
      if (mounted && current()) {
        notify(context, context.l10n.readingRuleSyncResult(uploaded));
      }
    } on CommunityBackendException catch (error) {
      if (!mounted || !current()) return;
      if (error.issue == CommunityIssue.stale) {
        // A sync conflict must not tear down the model and style drafts.
        try {
          final latest = await repository.load();
          if (!current()) return;
          _rulesChanged(latest);
        } catch (_) {
          if (mounted) notify(context, context.l10n.readingRuleReloadFailed);
          return;
        }
        if (!mounted) return;
      }
      final s = context.l10n;
      notify(context, switch (error.issue) {
        CommunityIssue.conflict => s.readingRuleSyncConflict,
        CommunityIssue.stale => s.readingRuleSyncStale,
        CommunityIssue.partial => s.readingRuleSyncPartial,
        _ => s.communityFailure(error.issue),
      });
    } catch (_) {
      if (mounted && current()) {
        notify(context, context.l10n.readingRuleSyncFailed);
      }
    } finally {
      privacy.removeListener(privacyChanged);
      WidgetsBinding.instance.removeObserver(this);
      _reviewRoute = null;
      _reviewOwner = null;
      if (mounted) setState(() => _syncing = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final scrollTabs =
        MediaQuery.sizeOf(context).width < 380 ||
        MediaQuery.textScalerOf(context).scale(14) > 17;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.suiteTitle),
          bottom: TabBar(
            isScrollable: scrollTabs,
            tabAlignment: scrollTabs ? TabAlignment.start : TabAlignment.fill,
            labelPadding: EdgeInsets.symmetric(
              horizontal: scrollTabs ? Space.md : Space.xs,
            ),
            tabs: [
              for (final name in [
                s.suiteModels,
                s.suiteStyle,
                s.glossary,
                s.suiteCleanup,
              ])
                Tab(
                  height: 58,
                  child: Text(name, maxLines: 2, textAlign: TextAlign.center),
                ),
            ],
          ),
        ),
        body: SafeArea(
          child: FutureBuilder(
            future: _settings,
            builder: (context, result) {
              if (result.connectionState != ConnectionState.done ||
                  _resetting) {
                return const Center(child: CircularProgressIndicator());
              }
              final data = _changed ?? result.data;
              if (result.hasError || data == null) {
                return EmptyPanel(
                  title: s.readingRuleLoadFailed,
                  message: s.readingRuleLoadHint,
                  action: Wrap(
                    children: [
                      TextButton(
                        onPressed: _reset,
                        child: Text(s.readingRuleResetSettings),
                      ),
                      FilledButton(onPressed: _refresh, child: Text(s.retry)),
                    ],
                  ),
                );
              }
              final server = data.server;
              return Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: TranslationServerEditor(
                    key: ObjectKey(widget.repository),
                    repository: widget.repository,
                    server: server,
                    savedModels: data.savedModels,
                    panels: (
                      refresh: _refresh,
                      actions: SettingsGroup(
                        children: [
                          if ((widget.service, server) case (
                            final CatalogTranslator translator,
                            final TranslationServer provider,
                          ))
                            CatalogTranslationTile(
                              service: translator,
                              server: provider,
                              revision: data.rules.revision,
                            ),
                          if ((widget.shared, ReadingScope.maybeOf(context))
                              case (final shared?, final reading?))
                            ActionTile(
                              icon: Icons.people_outline_rounded,
                              title: s.sharingTitle,
                              subtitle: s.sharingSettingsHint,
                              onTap: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                  builder: (_) => CommunityTranslationSettings(
                                    repository: shared,
                                    reading: reading,
                                  ),
                                ),
                              ),
                            ),
                          if (widget.savedRepository != null &&
                              widget.service != null)
                            FutureBuilder<int>(
                              future: _queueCount ??= _activeCount(),
                              builder: (context, state) {
                                final count = state.data ?? 0;
                                return ActionTile(
                                  icon: Icons.bookmarks_outlined,
                                  title: s.readingRuleSavedQueue,
                                  subtitle: count == 0
                                      ? s.readingRuleSavedQueueHint
                                      : s.readingRuleQueued(count),
                                  onTap: () async {
                                    await Navigator.of(context).push<void>(
                                      MaterialPageRoute(
                                        builder: (_) => SavedTranslationsPage(
                                          shared: widget.shared,
                                          savedRepository:
                                              widget.savedRepository!,
                                          service: widget.service!,
                                          repository: widget.repository,
                                          bookId: widget.bookId,
                                        ),
                                      ),
                                    );
                                    if (mounted) {
                                      _queueCount = null;
                                      setState(() {});
                                    }
                                  },
                                );
                              },
                            ),
                        ],
                      ),
                      glossary: ReadingRuleList(
                        key: ValueKey((RuleKind.glossary, widget.bookId)),
                        repository: widget.repository,
                        rules: data.rules,
                        kind: RuleKind.glossary,
                        bookId: widget.bookId,
                        bookTitle: widget.bookTitle,
                        onUpdated: _rulesChanged,
                        extra: SettingsGroup(
                          children: [
                            ActionTile(
                              icon: Icons.cloud_sync_outlined,
                              title: s.readingRuleSync,
                              subtitle: s.libraryCareGlossaryReviewHint,
                              onTap: _syncing != null
                                  ? null
                                  : () => _syncGlossaries(data.rules),
                            ),
                            if (_syncing == _GlossarySync.uploading)
                              const LinearProgressIndicator(),
                          ],
                        ),
                      ),
                      cleanup: ReadingRuleList(
                        key: ValueKey((RuleKind.replacement, widget.bookId)),
                        repository: widget.repository,
                        rules: data.rules,
                        kind: RuleKind.replacement,
                        bookId: widget.bookId,
                        bookTitle: widget.bookTitle,
                        onUpdated: _rulesChanged,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class ReadingRuleList extends StatefulWidget {
  const ReadingRuleList({
    super.key,
    required this.repository,
    required this.rules,
    required this.kind,
    required this.bookId,
    required this.bookTitle,
    this.extra,
    this.onUpdated,
  });
  final Widget? extra;
  final ValueChanged<TranslationSettings>? onUpdated;
  final TranslationRepository repository;
  final ReadingRules rules;
  final RuleKind kind;
  final int? bookId;
  final String? bookTitle;

  @override
  State<ReadingRuleList> createState() => _ReadingRuleListState();
}

class _ReadingRuleListState extends State<ReadingRuleList>
    with AutomaticKeepAliveClientMixin {
  late ReadingRules rules = widget.rules;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  String? _anchor;
  int _loadRequest = 0;
  ModalRoute<dynamic>? _selectionRoute;
  Timer? _debounce;
  (ReadingRules, RuleKind, int?)? _indexed;
  List<TextRule> _scoped = const [];
  List<TextRule> _textMatches = const [];
  final _typeCounts = List<int>.filled(TermType.values.length, 0);
  int _enabledCount = 0, _disabledCount = 0, _filterCount = 0;
  final _filtersByPattern = <(String, bool, bool), TextRule>{};
  bool? _enabled;
  TermType? _type;
  (String, bool?, TermType?)? _shownQuery;
  bool get _filtered => search.isNotEmpty || _enabled != null || _type != null;
  (String, bool?, TermType?) get _filterState => (_query.text, _enabled, _type);
  List<TextRule> _shown = const [];

  @override
  bool get wantKeepAlive => true;

  PageStorageBucket? _storage;
  Object get _location => (widget.repository, widget.kind, widget.bookId);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (SecurityScope.maybeOf(context)?.session.locked == true) {
      _resetSample();
    }
    final storage = PageStorage.maybeOf(context);
    if (storage == null || identical(storage, _storage)) return;
    _storage = storage;
    // Saving a model reloads the suite. Keep the chosen book and query with
    // the existing route's scroll offset, never in the saved preferences.
    final previous = storage.readState(context, identifier: _location);
    if (previous is (int?, String?, String, bool?, TermType?, String?)) {
      scope = previous.$1;
      scopeTitle = previous.$2;
      _query.text = previous.$3;
      search = _query.text.trim().toLowerCase();
      _enabled = previous.$4;
      _type = previous.$5;
      _anchor = previous.$6;
    }
  }

  @override
  void deactivate() {
    _settleSearch();
    _storage?.writeState(context, (
      scope,
      scopeTitle,
      _query.text,
      _enabled,
      _type,
      _anchor,
    ), identifier: _location);
    super.deactivate();
  }

  @override
  void dispose() {
    _closeSelection();
    _debounce?.cancel();
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  // Rule execution and order belong to the engine. Cache just this tab's
  // visible rows, so unrelated settings or theme updates don't rescan them.
  List<TextRule> _visible() {
    final key = (rules, widget.kind, scope);
    if (_indexed != key) {
      _indexed = key;
      _shownQuery = null;
      _scoped = <TextRule>[];
      _filterCount = 0;
      _filtersByPattern.clear();
      for (final entry in rules.entries) {
        if (entry.bookId != scope) continue;
        if (entry.kind == widget.kind) _scoped.add(entry);
        if (widget.kind == RuleKind.replacement &&
            entry.kind == RuleKind.filter) {
          _filterCount++;
          _filtersByPattern.putIfAbsent((
            entry.source,
            entry.isRegex,
            entry.matchCase,
          ), () => entry);
        }
      }
    }
    final query = (search, _enabled, _type);
    if (_shownQuery != query) {
      // Changing chips can reuse source, translation and note matches. Only
      // a longer query in the same scope can narrow a previous search.
      final previous = _shownQuery?.$1;
      if (previous != search) {
        final candidates = previous != null && search.startsWith(previous)
            ? _textMatches
            : _scoped;
        _textMatches = search.isEmpty
            ? _scoped
            : candidates
                  .where(
                    (entry) =>
                        entry.source.toLowerCase().contains(search) ||
                        entry.target.toLowerCase().contains(search) ||
                        entry.note.toLowerCase().contains(search),
                  )
                  .toList(growable: false);
      }
      // Each count predicts that chip's results with the other filter intact.
      _enabledCount = _disabledCount = 0;
      _typeCounts.fillRange(0, _typeCounts.length, 0);
      final narrowed = _enabled != null || _type != null ? <TextRule>[] : null;
      for (final entry in _textMatches) {
        final statusMatches = _enabled == null || entry.enabled == _enabled;
        final typeMatches = _type == null || entry.type == _type;
        if (typeMatches) {
          if (entry.enabled) {
            _enabledCount++;
          } else {
            _disabledCount++;
          }
        }
        if (glossary && statusMatches) _typeCounts[entry.type.index]++;
        if (statusMatches && typeMatches) narrowed?.add(entry);
      }
      _shown = narrowed ?? _textMatches;
      _shownQuery = query;
    }
    return _shown;
  }

  void _settleSearch() {
    _debounce?.cancel();
    _debounce = null;
    search = _query.text.trim().toLowerCase();
  }

  void _search(String value, {bool immediate = false}) {
    final pending = _debounce?.isActive == true;
    _debounce?.cancel();
    _debounce = null;
    final next = value.trim().toLowerCase();
    if (next == search) {
      if (pending) setState(() {});
      return;
    }
    _anchor = null;
    if (!immediate && next.isNotEmpty && _scoped.length > 80) {
      // Hide stale reorder and selection actions until the results settle.
      if (!pending) setState(() {});
      final generation = _sampleGeneration;
      _debounce = Timer(const Duration(milliseconds: 150), () {
        if (mounted &&
            generation == _sampleGeneration &&
            _query.text == value) {
          setState(_settleSearch);
        }
      });
    } else {
      setState(() => search = next);
    }
  }

  void _clearFilters() {
    _query.clear();
    setState(() {
      _settleSearch();
      _anchor = null;
      _enabled = null;
      _type = null;
    });
  }

  late Future<List<TextRule>>? _presets = _loadPresets();
  Future<List<TextRule>>? _loadPresets() => switch (widget.repository) {
    final RuleTools tools
        when widget.kind == RuleKind.replacement && widget.onUpdated != null =>
      tools.cleanupPresets(),
    _ => null,
  };

  @override
  void didUpdateWidget(ReadingRuleList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedOwner = !identical(widget.repository, oldWidget.repository);
    if (changedOwner ||
        widget.kind != oldWidget.kind ||
        widget.bookId != oldWidget.bookId) {
      _resetSample();
      _loadRequest++;
      _busy = false;
      _reloadFailed = false;
      _anchor = null;
      if (changedOwner || widget.kind != oldWidget.kind) {
        _query.clear();
        _enabled = null;
        _type = null;
        _presets = _loadPresets();
      }
      _settleSearch();
      _scope = widget.bookId;
      scopeTitle = widget.bookTitle;
    }
    if (changedOwner || widget.rules.revision > rules.revision) {
      rules = widget.rules;
      _reloadFailed = false;
    }
  }

  Future<void> _filters() async {
    final generation = _sampleGeneration;
    final repository = widget.repository;
    final bookId = scope;
    final title = scopeTitle;
    final opened = rules;
    _settleSearch();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ReadingRuleList(
          repository: repository,
          rules: opened,
          kind: RuleKind.filter,
          bookId: bookId,
          bookTitle: title,
        ),
      ),
    );
    if (mounted && generation == _sampleGeneration) await _reload();
  }

  late int? _scope = widget.bookId;
  int? get scope => _scope;
  set scope(int? value) {
    if (_scope != value) {
      _resetSample();
      _anchor = null;
      _settleSearch();
    }
    _scope = value;
  }

  // Keep pasted text out of PageStorage. An older editor may still have a
  // callback after a book, rule kind or repository change.
  String _sample = '';
  int _sampleGeneration = 0;

  void _resetSample() {
    _closeSelection();
    _sampleGeneration++;
    _sample = '';
  }

  ValueChanged<String> get _onSample {
    final generation = _sampleGeneration;
    return (value) {
      if (mounted && generation == _sampleGeneration) _sample = value;
    };
  }

  late String? scopeTitle = widget.bookTitle;

  Future<void> _chooseBook(RuleTools tools) async {
    final generation = _sampleGeneration;
    final kind = widget.kind;
    final selected = scope;
    if (_debounce?.isActive == true) setState(_settleSearch);
    final book = await sheet<RuleBook>(
      context,
      _RuleBookPicker(tools: tools, kind: kind, selectedId: selected),
    );
    if (book == null ||
        !mounted ||
        generation != _sampleGeneration ||
        scope != selected ||
        widget.kind != kind ||
        !identical(tools, widget.repository) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    setState(() {
      scope = book.id;
      scopeTitle = book.title;
    });
  }

  String search = '';
  bool get glossary => widget.kind == RuleKind.glossary;
  bool _busy = false;
  bool _reloadFailed = false;

  Future<void> _reload() async {
    if (!mounted) return;
    final request = ++_loadRequest;
    bool current() => mounted && request == _loadRequest;
    final previous = rules.revision;
    final repository = widget.repository;
    setState(() => _busy = true);
    try {
      final updated = await repository.load();
      if (current() &&
          identical(repository, widget.repository) &&
          updated.rules.revision >= rules.revision) {
        setState(() {
          rules = updated.rules;
          _reloadFailed = false;
        });
        widget.onUpdated?.call(updated);
      }
    } catch (_) {
      if (current() &&
          identical(repository, widget.repository) &&
          previous == rules.revision) {
        setState(() => _reloadFailed = true);
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  Future<void> _edit({TextRule? entry, TextRule? copyFrom}) async {
    if (_busy ||
        _reloadFailed ||
        ModalRoute.isCurrentOf(context) != true ||
        SecurityScope.maybeOf(context)?.sealed == true) {
      return;
    }
    final seed = copyFrom ?? entry;
    if (seed != null &&
        (seed.bookId != scope ||
            seed.kind != widget.kind ||
            !rules.entries.contains(seed))) {
      return;
    }
    if (_debounce?.isActive == true) setState(_settleSearch);
    final generation = _sampleGeneration;
    bool current() => mounted && generation == _sampleGeneration;
    var before = rules;
    TextRule? saved;
    RuleBook? destination;
    var submittedRevision = before.revision;
    final repository = widget.repository;
    Future<RuleBook?> pickBook(BuildContext editor, int? selected) async {
      if (!current() || repository is! RuleTools) return null;
      final book = await sheet<RuleBook>(
        editor,
        RuleDraftGuard(
          child: _RuleBookPicker(
            tools: repository as RuleTools,
            kind: widget.kind,
            selectedId: selected,
          ),
        ),
      );
      if (!current() ||
          book == null ||
          !editor.mounted ||
          ModalRoute.isCurrentOf(editor) != true) {
        return null;
      }
      destination = book;
      return book;
    }

    final changed = await sheet<bool>(
      context,
      RuleDraftGuard(
        child: RuleEditor(
          repository: repository,
          kind: widget.kind,
          bookId: scope,
          bookTitle: scopeTitle,
          copyBook: copyFrom != null && widget.bookId != null && scope == null
              ? (id: widget.bookId!, title: widget.bookTitle)
              : null,
          entry: entry,
          copyFrom: copyFrom,
          pickBook: copyFrom != null && repository is RuleTools
              ? pickBook
              : null,
          sample: copyFrom == null ? _sample : '',
          onSample: copyFrom == null ? _onSample : null,
          revision: rules.revision,
          onSaved: (draft, revision) {
            if (!current()) return;
            if (rules.revision == revision) before = rules;
            saved = draft;
            submittedRevision = revision;
          },
          onConflict: () async {
            if (!current()) return;
            await _reload();
            if (current()) before = rules;
          },
          currentRules: () => current() && !_reloadFailed ? rules : null,
        ),
      ),
      enableDrag: false,
    );
    if (changed != true || !current()) return;
    final filters = _filterState;
    await _reload();
    if (!mounted ||
        !current() ||
        _reloadFailed ||
        saved == null ||
        ModalRoute.isCurrentOf(context) != true ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    if (_debounce?.isActive == true) setState(_settleSearch);
    _revealSave(
      saved!,
      submittedRevision,
      before,
      keepPosition: filters != _filterState,
      destination: destination,
    );
  }

  void _jumpToRule(String? id) {
    FocusScope.of(context).unfocus();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    setState(() => _anchor = id);
  }

  void _revealSave(
    TextRule draft,
    int revision,
    ReadingRules before, {
    required bool keepPosition,
    RuleBook? destination,
  }) {
    final s = context.l10n;
    // Rust assigns the ID on insertion. Never infer it from position or a
    // matching phrase, especially after another editor changed the list.
    TextRule? result;
    if (rules.revision == revision + 1) {
      if (draft.id.isNotEmpty) {
        result = rules.entries.where((row) => row.id == draft.id).firstOrNull;
      } else if (before.revision == revision &&
          rules.entries.length == before.entries.length + 1) {
        final known = {for (final row in before.entries) row.id};
        result = rules.entries
            .where((row) => !known.contains(row.id))
            .singleOrNull;
      }
    }
    if (result == null ||
        result.id.isEmpty ||
        result.kind != widget.kind ||
        result.bookId != draft.bookId ||
        result.source != draft.source) {
      notify(context, s.libraryCareRuleSavedOutside);
      return;
    }
    final id = result.id;
    final target = result.bookId;
    final otherScope = target != scope;
    final hidden = !otherScope && !_visible().any((row) => row.id == id);
    if (!otherScope && !hidden && !keepPosition) _jumpToRule(id);
    final generation = _sampleGeneration;
    final filterState = _filterState;
    final action = SnackBarAction(
      label: hidden
          ? s.clearFilters
          : otherScope || keepPosition
          ? s.open
          : s.activityBackToTop,
      onPressed: () {
        if (!mounted ||
            generation != _sampleGeneration ||
            _busy ||
            rules.revision != revision + 1 ||
            filterState != _filterState ||
            ModalRoute.isCurrentOf(context) != true ||
            !TickerMode.valuesOf(context).enabled) {
          return;
        }
        if (otherScope) {
          setState(() {
            scope = target;
            scopeTitle = target == null
                ? null
                : destination?.id == target
                ? destination?.title
                : widget.bookTitle;
          });
          _revealSave(draft, revision, before, keepPosition: false);
          return;
        }
        if (hidden) _clearFilters();
        _jumpToRule(hidden || keepPosition ? id : null);
      },
    );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          persist: true,
          // The default action row gives the button unbounded width even
          // after it moves to its own line. Constrain long scaled labels too.
          content: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: [
              Text(
                otherScope
                    ? s.libraryCareRuleCopySaved
                    : hidden
                    ? s.libraryCareRuleSavedHidden
                    : s.libraryCareSavedRule,
              ),
              action,
            ],
          ),
        ),
      );
  }

  void _closeSelection() {
    final route = _selectionRoute;
    if (route == null) return;
    _selectionRoute = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  Future<void> _selectRules(ReadingRuleSelection owner) async {
    if (_busy ||
        _reloadFailed ||
        _selectionRoute != null ||
        _debounce?.isActive == true ||
        ModalRoute.isCurrentOf(context) != true ||
        !identical(widget.repository, owner)) {
      return;
    }
    final security = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final session = security?.coverSession;
    bool blocked() =>
        security?.sealed == true ||
        security?.session.adultLocked == true ||
        security?.coverSession != session ||
        reading?.incognito == true;
    if (blocked()) {
      notify(context, context.l10n.catalogTextPrivacy);
      return;
    }
    final revision = rules.revision;
    final generation = _sampleGeneration;
    final filters = _filterState;
    final bookId = scope;
    final title = scopeTitle;
    final kind = widget.kind;
    final matches = List<TextRule>.unmodifiable(_visible());
    if (matches.isEmpty) return;
    FocusScope.of(context).unfocus();
    var revoked = false;
    void privacyChanged() {
      if (blocked()) {
        revoked = true;
        _closeSelection();
      }
    }

    final privacy = Listenable.merge([security, reading])
      ..addListener(privacyChanged);
    final _RuleChange? choice;
    try {
      choice = await showDialog<_RuleChange>(
        context: context,
        builder: (dialog) {
          _selectionRoute = ModalRoute.of(dialog);
          if (!mounted ||
              generation != _sampleGeneration ||
              revoked ||
              blocked()) {
            _closeSelection();
            return const SizedBox.shrink();
          }
          return RuleDraftGuard(
            child: _RuleSelection(
              matches: matches,
              bookTitle: title,
              filters: filters,
            ),
          );
        },
      );
    } finally {
      privacy.removeListener(privacyChanged);
      _selectionRoute = null;
    }
    if (!mounted ||
        choice == null ||
        choice.ids.isEmpty ||
        revoked ||
        blocked() ||
        generation != _sampleGeneration ||
        scope != bookId ||
        widget.kind != kind ||
        !identical(widget.repository, owner) ||
        _filterState != filters ||
        !identical(SecurityScope.maybeOf(context), security) ||
        !identical(ReadingScope.maybeOf(context), reading) ||
        ModalRoute.isCurrentOf(context) != true ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    final approved = choice;
    await _change(
      revision,
      () => owner.setRulesEnabled(
        approved.ids,
        enabled: approved.enabled,
        revision: revision,
      ),
    );
  }

  Future<void> _change(int revision, Future<void> Function() save) async {
    if (_busy || _reloadFailed) return;
    if (revision != rules.revision) {
      notify(context, context.l10n.readingRuleStale);
      return;
    }
    final generation = _sampleGeneration;
    bool current() => mounted && generation == _sampleGeneration;
    setState(() => _busy = true);
    try {
      await save();
      if (current()) await _reload();
    } catch (error) {
      if (!current()) return;
      final issue = error is RuleFailure ? error.issue : RuleIssue.storage;
      if (issue == RuleIssue.stale) await _reload();
      if (mounted && current() && !_reloadFailed) {
        notify(
          context,
          issue == RuleIssue.unsupported
              ? context.l10n.libraryCareRuleSelectionUpgrade
              : issue.message(context.l10n),
        );
      }
    } finally {
      if (current()) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = context.l10n;
    final entries = _visible();
    final editingBlocked = _busy || _debounce?.isActive == true;
    final anchor = _anchor == null
        ? -1
        : entries.indexWhere((row) => row.id == _anchor);
    final revision = rules.revision;
    return Scaffold(
      appBar: widget.onUpdated != null
          ? null
          : AppBar(
              title: Text(switch (widget.kind) {
                RuleKind.glossary => s.glossary,
                RuleKind.replacement => s.readingRuleReplacements,
                RuleKind.filter => s.readingRuleFilters,
              }),
              actions: [
                IconButton(
                  tooltip: widget.kind.addLabel(s),
                  onPressed: _busy || _reloadFailed ? null : () => _edit(),
                  icon: const Icon(Icons.add_rounded),
                ),
              ],
            ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: _reloadFailed
                ? EmptyPanel(
                    title: s.readingRuleReloadFailed,
                    message: s.savedTranslationStorageHint,
                    action: FilledButton(
                      onPressed: _busy ? null : _reload,
                      child: Text(s.retry),
                    ),
                  )
                : NotificationListener<ScrollStartNotification>(
                    onNotification: (event) {
                      if (event.depth == 0 && event.dragDetails != null) {
                        FocusScope.of(context).unfocus();
                      }
                      return false;
                    },
                    child: ChapterList(
                      key: PageStorageKey(_location),
                      controller: _scroll,
                      padding: const EdgeInsets.symmetric(
                        horizontal: Space.page,
                      ),
                      endPadding: Space.xl,
                      header: Padding(
                        padding: const EdgeInsets.only(top: Space.sm),
                        child: _header(entries.length),
                      ),
                      count: entries.length,
                      anchor: anchor < 0 ? null : anchor,
                      row: (context, index) {
                        final entry = entries[index];
                        final reorder =
                            !glossary &&
                            entries.length > 1 &&
                            !_filtered &&
                            _query.text.trim().isEmpty;
                        return ListTile(
                          key: ValueKey(entry.id),
                          selected: anchor == index,
                          selectedTileColor: Theme.of(context)
                              .colorScheme
                              .secondaryContainer,
                          contentPadding: EdgeInsets.zero,
                          title: MetadataLabel(entry.source, maxLines: 3),
                          subtitle: Text(
                            _ruleDetail(entry, s),
                            maxLines: 4,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: editingBlocked
                              ? null
                              : () => _edit(entry: entry),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Semantics(
                                label: s.readingRuleEnable(entry.source),
                                child: Switch(
                                  value: entry.enabled,
                                  onChanged: editingBlocked
                                      ? null
                                      : (_) => _change(
                                          revision,
                                          () => widget.repository.putRule(
                                            entry.toggle(),
                                            revision: revision,
                                          ),
                                        ),
                                ),
                              ),
                              if (!reorder)
                                IconButton(
                                  tooltip: s.libraryCareCopyRule,
                                  icon: const Icon(Icons.copy_outlined),
                                  onPressed: editingBlocked
                                      ? null
                                      : () => _edit(copyFrom: entry),
                                )
                              else
                                PopupMenuButton<int>(
                                  enabled: !editingBlocked,
                                  tooltip: s.moreOptions,
                                  onSelected: (direction) {
                                    if (!mounted ||
                                        rules.revision != revision) {
                                      return;
                                    }
                                    if (direction == 0) {
                                      _edit(copyFrom: entry);
                                      return;
                                    }
                                    if (scope != entry.bookId ||
                                        _filtered ||
                                        _query.text.trim().isNotEmpty) {
                                      return;
                                    }
                                    _change(
                                      revision,
                                      () => widget.repository.moveRule(
                                        entry.id,
                                        direction,
                                        revision: revision,
                                      ),
                                    );
                                  },
                                  itemBuilder: (_) => [
                                    PopupMenuItem(
                                      value: 0,
                                      child: Text(s.libraryCareCopyRule),
                                    ),
                                    if (index > 0)
                                      PopupMenuItem(
                                        value: -1,
                                        child: Text(s.readingRuleMoveUp),
                                      ),
                                    if (index + 1 < entries.length)
                                      PopupMenuItem(
                                        value: 1,
                                        child: Text(s.readingRuleMoveDown),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _presetGroup(Future<List<TextRule>> presets) {
    final s = context.l10n;
    return FutureBuilder<List<TextRule>>(
      future: presets,
      builder: (context, result) {
        final rows = result.data;
        if (result.hasError) {
          return TextButton(
            onPressed: () => setState(() {
              _presets = (widget.repository as RuleTools).cleanupPresets();
            }),
            child: Text(s.retry),
          );
        }
        if (rows == null) return const LinearProgressIndicator();
        return Card(
          color: Theme.of(context).colorScheme.surfaceContainer,
          margin: const EdgeInsets.only(bottom: Space.lg),
          child: Padding(
            padding: const EdgeInsets.all(Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  s.cleanupPresets,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Text(
                  scope == null
                      ? s.readingRuleGlobalHint
                      : s.readingRuleBookHint,
                ),
                for (final preset in rows) _preset(preset),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _preset(TextRule preset) {
    final s = context.l10n;
    final revision = rules.revision;
    final current =
        _filtersByPattern[(preset.source, preset.isRegex, preset.matchCase)];
    final (label, hint) = switch (preset.id) {
      'navigation' => (s.cleanupNavigation, s.suiteNavigation),
      'promotion' => (s.cleanupPromotion, s.suitePromotion),
      'watermark' => (s.cleanupWatermark, s.suiteWatermark),
      'brackets' => (s.cleanupBrackets, s.suiteBrackets),
      _ => (preset.source, s.readingRuleRemoveLines),
    };
    final rule =
        current ??
        TextRule(
          id: '',
          source: preset.source,
          target: preset.target,
          kind: preset.kind,
          bookId: scope,
          enabled: true,
          isRegex: preset.isRegex,
          matchCase: preset.matchCase,
        );
    return Column(
      key: ValueKey(preset.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          title: Text(label),
          subtitle: Text(hint),
          contentPadding: EdgeInsets.zero,
          value: current?.enabled ?? false,
          onChanged: _busy || _reloadFailed
              ? null
              : (enabled) {
                  if (scope != rule.bookId) return;
                  _change(
                    revision,
                    () => widget.repository.putRule(
                      rule.enabled == enabled ? rule : rule.toggle(),
                      revision: revision,
                    ),
                  );
                },
        ),
        if (widget.repository case final RuleTools tools)
          Semantics(
            label: label,
            child: TextButton.icon(
              icon: const Icon(Icons.preview_outlined),
              label: Text(s.cleanupPreview),
              onPressed: _busy || _reloadFailed
                  ? null
                  : () => showRulePreview(
                      context,
                      tools,
                      rule,
                      sample: _sample,
                      onSample: _onSample,
                    ),
            ),
          ),
      ],
    );
  }

  Widget _header(int count) {
    final s = context.l10n;
    final searching = _debounce?.isActive == true;
    String filterLabel(String label, int matches) =>
        searching || _scoped.length < 2
        ? label
        : s.categoryRuleSmartCount(label, matches);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.onUpdated != null) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  glossary ? s.suiteDictionary : s.suiteReplacements,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(width: Space.xs),
              Flexible(
                fit: FlexFit.loose,
                child: FilledButton.icon(
                  onPressed: _busy || _reloadFailed ? null : () => _edit(),
                  icon: const Icon(Icons.add),
                  label: Text(widget.kind.addLabel(s)),
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.sm),
        ],
        if (widget.bookId != null || widget.repository is RuleTools) ...[
          Wrap(
            spacing: Space.sm,
            children: [
              ChoiceChip(
                label: Text(s.libraryCareGlobalRules),
                selected: scope == null,
                onSelected: _busy
                    ? null
                    : (_) => setState(() {
                        scope = null;
                        scopeTitle = null;
                      }),
              ),
              if (widget.bookId != null)
                ChoiceChip(
                  label: Text(s.readingRuleThisBook),
                  selected: scope == widget.bookId,
                  onSelected: _busy
                      ? null
                      : (_) => setState(() {
                          scope = widget.bookId;
                          scopeTitle = widget.bookTitle;
                        }),
                ),
              if (widget.repository case final RuleTools tools)
                ActionChip(
                  avatar: const Icon(Icons.library_books_outlined),
                  label: Text(s.cleanupBooks),
                  onPressed: _busy ? null : () => _chooseBook(tools),
                ),
            ],
          ),
          if (scope case final bookId?)
            MetadataLabel(scopeTitle ?? s.readingRuleBook(bookId), maxLines: 2),
          const SizedBox(height: Space.md),
        ],
        if (widget.repository case final RuleSetPreview preview) ...[
          OutlinedButton.icon(
            icon: const Icon(Icons.preview_outlined),
            label: Text(s.libraryCarePreviewEnabled),
            onPressed: _busy || _reloadFailed
                ? null
                : () => showRuleSetPreview(
                    context,
                    preview,
                    bookId: scope,
                    bookTitle: scopeTitle,
                    glossary: glossary,
                    revision: rules.revision,
                    sample: _sample,
                    onSample: _onSample,
                  ),
          ),
          const SizedBox(height: Space.md),
        ],
        _RuleSearchField(
          controller: _query,
          onChanged: _search,
          onSubmitted: (value) => _search(value, immediate: true),
        ),
        if (_scoped.isNotEmpty || _filtered) ...[
          const SizedBox(height: Space.sm),
          Wrap(
            spacing: Space.sm,
            children: [
              for (final status in [true, false])
                FilterChip(
                  label: Text(
                    filterLabel(
                      status ? s.enabled : s.disabled,
                      status ? _enabledCount : _disabledCount,
                    ),
                  ),
                  selected: _enabled == status,
                  onSelected: (selected) => setState(() {
                    _settleSearch();
                    _anchor = null;
                    _enabled = selected ? status : null;
                  }),
                ),
              if (glossary)
                for (final type in TermType.values)
                  FilterChip(
                    label: Text(
                      filterLabel(type.label(s), _typeCounts[type.index]),
                    ),
                    selected: _type == type,
                    onSelected: (selected) => setState(() {
                      _settleSearch();
                      _anchor = null;
                      _type = selected ? type : null;
                    }),
                  ),
              if (_filtered)
                TextButton(
                  onPressed: _clearFilters,
                  child: Text(s.clearFilters),
                ),
              if (widget.repository case final ReadingRuleSelection owner
                  when count > 0 && _scoped.length > 1)
                TextButton.icon(
                  icon: const Icon(Icons.checklist_rounded),
                  label: Text(s.select),
                  onPressed: _busy || _debounce?.isActive == true
                      ? null
                      : () => _selectRules(owner),
                ),
            ],
          ),
          const SizedBox(height: Space.xs),
          Semantics(
            liveRegion: true,
            child: Text(
              searching
                  ? s.loading
                  : _filtered
                  ? s.libraryCareRuleMatches(
                      s.formatNumber(count),
                      s.formatNumber(_scoped.length),
                    )
                  : s.cleanupCount(s.formatNumber(count)),
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
        ],
        const SizedBox(height: Space.md),
        if (_presets case final presets? when !_filtered && !searching)
          _presetGroup(presets),
        Text(switch (widget.kind) {
          RuleKind.glossary => s.readingRuleGlossaryInfo,
          RuleKind.replacement => s.readingRuleReplacementsInfo,
          RuleKind.filter => s.readingRuleFiltersInfo,
        }, style: Theme.of(context).textTheme.bodyMedium),
        if (widget.onUpdated != null && !glossary)
          ActionTile(
            icon: Icons.filter_alt_outlined,
            title: _filterCount == 0
                ? s.readingRuleFilters
                : s.categoryRuleSmartCount(s.readingRuleFilters, _filterCount),
            subtitle: s.readingRuleFiltersHint,
            onTap: _busy ? null : _filters,
          ),
        ?widget.extra,
        if (_busy) const LinearProgressIndicator(),
        if (count == 0 && !searching) ...[
          const SizedBox(height: Space.section),
          Text(
            _filtered
                ? s.noMatchesFound
                : switch (widget.kind) {
                    RuleKind.glossary => s.readingRuleEmptyGlossary,
                    RuleKind.replacement => s.readingRuleEmptyReplacements,
                    RuleKind.filter => s.readingRuleEmptyFilters,
                  },
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }
}

class _RuleSearchField extends StatelessWidget {
  const _RuleSearchField({
    required this.controller,
    required this.onChanged,
    required this.onSubmitted,
    this.books = false,
    this.label,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final bool books;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    return TextField(
      controller: controller,
      textInputAction: TextInputAction.search,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      maxLength: books ? 128 : null,
      decoration: InputDecoration(
        counterText: '',
        prefixIcon: books
            ? IconButton(
                tooltip: s.search,
                icon: const Icon(Icons.search_rounded),
                onPressed: () => onSubmitted(controller.text),
              )
            : const Icon(Icons.search_rounded),
        labelText:
            label ??
            (books ? s.communitySearchStories : s.libraryCareRuleSearch),
        suffixIcon: ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) => value.text.isEmpty
              ? const SizedBox.shrink()
              : IconButton(
                  tooltip: s.clearSearch,
                  icon: const Icon(Icons.clear_rounded),
                  onPressed: () {
                    controller.clear();
                    onChanged('');
                  },
                ),
        ),
      ),
    );
  }
}
