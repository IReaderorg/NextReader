import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport, RenderBox;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/mira.dart';
import '../../../design/motion.dart';
import '../../../design/navigation.dart' show CountBadge;
import '../../../design/reader_tabs.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../library/domain/library.dart';
import '../../library/domain/shelf/shelf_queries.dart';
import '../../library/domain/shelf/shelf_selection.dart';
import '../../library/domain/shelf/shelf_view.dart';
import '../../library/presentation/book_cover.dart';
import '../../library/presentation/book_lookup.dart';
import '../../library/presentation/selection_shortcut.dart';
import '../../library/presentation/shelf_pages.dart';
import '../../security/security_controller.dart';
import '../../video/presentation/video_player_page.dart'
    show buildOfflineMediaView;
import '../domain/downloads.dart';
import '../domain/source_library.dart';
import '../download_services.dart';
import 'download_messages.dart';
import 'storage_cleanup_page.dart';

part 'download_queue_view.dart';
part 'download_queue_window.dart';
part 'download_batch_status.dart';
part 'downloaded_books.dart';

enum _QueueAction { pause, resume, retry, cancel, clear, storage, selectAll }

// Keep the scope from the menu the reader saw, even when a pending search
// finishes and the toolbar rebuilds while that menu is open.
typedef _QueueChoice = (_QueueAction, _QueueActions, _QueuePresentation);

enum DownloadsTab { queue, downloaded, media }

Future<void> showDownloads(
  BuildContext context, {
  DownloadsTab initialTab = DownloadsTab.queue,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(builder: (_) => DownloadsPage(initialTab: initialTab)),
);

class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key, this.initialTab = DownloadsTab.queue});

  final DownloadsTab initialTab;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage>
    with WidgetsBindingObserver {
  _QueueWindow? _window;
  bool _foreground = true;
  bool _visible = false;
  bool _sealed = false;
  SecurityController? _security;
  ReadingPreferences? _reading;
  bool _privacyRetired = false;
  int? _session;
  bool _incognito = false;
  bool _leaving = false;
  late DownloadsTab _tab = widget.initialTab;
  final _saved = GlobalKey<_DownloadedBooksState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  // Inherited notifications can combine an entry into private mode and an
  // exit in one frame. Retire pending lookups and controls immediately.
  void _privacyChanged() {
    if ((_reading?.incognito == true) != _incognito) _privacyRetired = true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = context.dependOnInheritedWidgetOfExactType<DownloadScope>()!;
    final service = scope.downloads;
    final security = SecurityScope.maybeOf(context);
    final settings = ReadingScope.maybeOf(context);
    if (!identical(_reading, settings)) {
      _reading?.removeListener(_privacyChanged);
      _reading = settings;
      _reading?.addListener(_privacyChanged);
      _privacyRetired = true;
    }
    final incognito = settings?.incognito == true;
    final artwork = security?.hideArtwork != true;
    final sealed = security?.sealed == true;
    if (_window?.service != service ||
        _window?.artwork != artwork ||
        _sealed != sealed ||
        _session != security?.coverSession ||
        _privacyRetired ||
        _incognito != incognito ||
        !identical(security, _security)) {
      if (_window?.service != service) _tab = widget.initialTab;
      _security = security;
      _session = security?.coverSession;
      _privacyRetired = false;
      _incognito = incognito;
      _window?.dispose();
      late final _QueueWindow window;
      window = _QueueWindow(
        service,
        artwork: artwork,
        current: () => _current(window),
        onIssue: (error) {
          if (_current(window)) notify(context, context.l10n.problem(error));
        },
      );
      _window = window;
    }
    _sealed = sealed;
    _visible =
        !_leaving && !_sealed && (ModalRoute.isCurrentOf(context) ?? true);
    final canDownloaded =
        settings?.incognito == false && scope.onOpenBook != null && !_sealed;
    final canMedia = settings?.incognito == false && !_sealed;
    if ((_tab == DownloadsTab.downloaded && !canDownloaded) ||
        (_tab == DownloadsTab.media && !canMedia)) {
      _tab = DownloadsTab.queue;
    }
    _window!.watch(_visible && _foreground && _tab == DownloadsTab.queue);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _window?.background();
    _window?.watch(_visible && _foreground && _tab == DownloadsTab.queue);
    if (mounted && _tab == DownloadsTab.downloaded) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _reading?.removeListener(_privacyChanged);
    _window?.dispose();
    super.dispose();
  }

  bool _current(_QueueWindow owner) =>
      mounted &&
      !_privacyRetired &&
      !_leaving &&
      _foreground &&
      !_sealed &&
      _window == owner &&
      DownloadScope.of(context) == owner.service &&
      _security?.coverSession == _session &&
      (context
                  .getInheritedWidgetOfExactType<ReadingScope>()
                  ?.notifier
                  ?.incognito ==
              true) ==
          _incognito &&
      context
              .getInheritedWidgetOfExactType<SecurityScope>()
              ?.notifier
              ?.sealed !=
          true &&
      ModalRoute.isCurrentOf(context) != false;

  void _transfer(
    _QueueWindow owner,
    _Transfer action,
    _QueueActions shown,
    _QueuePresentation snapshot,
  ) {
    FocusScope.of(context).unfocus();
    unawaited(
      owner.run(
        () => owner.transfer(
          action,
          shown,
          snapshot,
          confirmCancel: (targets) => _confirmCancel(owner, snapshot, targets),
        ),
      ),
    );
  }

  Future<bool> _confirmCancel(
    _QueueWindow owner,
    _QueuePresentation snapshot,
    List<DownloadJob> targets,
  ) async {
    final page = ModalRoute.of(context);
    final security = _security;
    final session = _session;
    final reading = ReadingScope.maybeOf(context);
    final private = _incognito;
    var revoked = false;
    bool valid() =>
        !revoked &&
        mounted &&
        _foreground &&
        !_leaving &&
        page?.isActive == true &&
        identical(owner, _window) &&
        owner._session == snapshot.session &&
        security?.coverSession == session &&
        security?.sealed != true &&
        (reading?.incognito == true) == private;
    if (!valid()) return false;
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) {
        final route = ModalRoute.of(dialog)!;
        if (!valid() ||
            !route.isCurrent ||
            !identical(security, SecurityScope.maybeOf(dialog)) ||
            !identical(reading, ReadingScope.maybeOf(dialog))) {
          revoked = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (route.isActive) route.navigator?.removeRoute(route);
          });
          return const SizedBox.shrink();
        }
        final s = dialog.l10n;
        return AlertDialog(
          title: Text(s.bookFlowCancelSelected(targets.length)),
          content: SizedBox(
            width: 420,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: targets.length + 1,
              itemBuilder: (_, index) {
                if (index == 0) return Text(s.bookFlowCancelSelectedHint);
                final job = targets[index - 1];
                return Padding(
                  padding: const EdgeInsets.only(top: Space.md),
                  child: Text(s.bookFlowLibraryBook(job.bookId, job.title)),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: Text(s.back),
            ),
            FilledButton(
              onPressed: () {
                if (route.isCurrent) Navigator.pop(dialog, valid());
              },
              child: Text(s.confirm),
            ),
          ],
        );
      },
    );
    return approved == true && valid() && _current(owner);
  }

  Future<void> _clearAll(_QueueWindow owner, _QueuePresentation snapshot) =>
      owner.run(() async {
        bool wholeQueue() =>
            !owner.view.filtered &&
            !owner.view.searching &&
            !owner.view.selection.active;
        if (!wholeQueue()) throw const DownloadException(DownloadIssue.stale);
        final permitted = owner._permission();
        final clear = await owner.service.queue.reviewClear(snapshot.revision);
        if (!mounted || !permitted()) return;
        if (owner.presented != snapshot) {
          throw const DownloadException(DownloadIssue.stale);
        }
        final strings = context.l10n;
        final displayed = owner._jobs;
        final before = owner._watchRead;
        final ok = await confirmReaderAction(
          context,
          strings.downloadClearTitle,
          strings.downloadClearHint,
          action: strings.downloadClearAll,
        );
        if (!ok ||
            !await owner._currentAfterReview(snapshot, before) ||
            !_current(owner) ||
            owner._session != snapshot.session) {
          return;
        }
        if (!wholeQueue() ||
            owner.view.changed(displayed, owner.service.queue.jobs)) {
          throw const DownloadException(DownloadIssue.stale);
        }
        await clear();
        if (mounted && _current(owner)) {
          notify(context, context.l10n.downloadCleared);
        }
      });

  void _storage(_QueueWindow owner) {
    if (!_current(owner) ||
        owner._busy ||
        owner.view.searching ||
        owner.view.selection.active) {
      return;
    }
    showStorageCleanup(context);
  }

  List<Widget> _actions(_QueueWindow owner, _QueueActions actions) {
    final s = context.l10n;
    final selected = actions.selected > 0;
    final filtered = actions.filtered;
    final browsing = !selected && !actions.searching;
    final compact =
        browsing &&
        actions.any &&
        (MediaQuery.sizeOf(context).width < 460 ||
            MediaQuery.textScalerOf(context).scale(12) > 18);
    PopupMenuItem<_QueueChoice> command(
      _QueueAction action,
      IconData icon,
      String label,
    ) => PopupMenuItem(
      value: (action, actions, owner.presented),
      child: Row(
        children: [
          Icon(icon),
          const SizedBox(width: Space.sm),
          Expanded(child: Text(label)),
        ],
      ),
    );

    return [
      if (actions.searching && !selected)
        IconButton(
          tooltip: s.clearSearch,
          onPressed: actions.busy
              ? null
              : () {
                  if (!_current(owner) ||
                      owner._busy ||
                      !owner.view.searching) {
                    return;
                  }
                  owner.search.clear();
                  owner.searchChanged('');
                },
          icon: const Icon(Icons.clear_rounded),
        ),
      if (browsing && !compact)
        IconButton(
          tooltip: s.downloadStorageCleanup,
          icon: const Icon(Icons.cleaning_services_outlined),
          onPressed: actions.busy ? null : () => _storage(owner),
        ),
      if (actions.any &&
          (browsing && (!filtered || compact || owner.view.ids.isNotEmpty) ||
              actions.pause + actions.resume + actions.retry > 0))
        PopupMenuButton<_QueueChoice>(
          enabled: !actions.busy,
          tooltip: s.downloadActions,
          onSelected: (choice) {
            if (!_current(owner) || owner._busy) return;
            final (value, shown, snapshot) = choice;
            if (owner._session != snapshot.session ||
                owner.view.version != shown.version ||
                owner.search.text.trim() != owner.view.query) {
              notify(context, s.downloadChanged);
              return;
            }
            switch (value) {
              case _QueueAction.storage:
                _storage(owner);
              case _QueueAction.selectAll:
                owner.select(null, all: true, shown: snapshot);
              case _QueueAction.pause:
                _transfer(owner, _Transfer.pause, shown, snapshot);
              case _QueueAction.resume:
                _transfer(owner, _Transfer.resume, shown, snapshot);
              case _QueueAction.retry:
                _transfer(owner, _Transfer.retry, shown, snapshot);
              case _QueueAction.cancel:
                _transfer(owner, _Transfer.cancel, shown, snapshot);
              case _QueueAction.clear:
                unawaited(_clearAll(owner, snapshot));
            }
          },
          itemBuilder: (_) => [
            if (actions.pause > 0)
              command(
                _QueueAction.pause,
                Icons.pause_rounded,
                selected
                    ? s.bookFlowPauseSelected(actions.pause)
                    : filtered
                    ? s.bookFlowPauseMatches(actions.pause)
                    : s.bookFlowPauseQueue(actions.pause),
              ),
            if (actions.resume > 0)
              command(
                _QueueAction.resume,
                Icons.play_arrow_rounded,
                selected
                    ? s.bookFlowResumeSelected(actions.resume)
                    : filtered
                    ? s.bookFlowResumeMatches(actions.resume)
                    : s.bookFlowResumeQueue(actions.resume),
              ),
            if (actions.retry > 0)
              command(
                _QueueAction.retry,
                Icons.refresh_rounded,
                selected
                    ? s.bookFlowRetrySelectedJobs(actions.retry)
                    : filtered
                    ? s.bookFlowRetryMatches(actions.retry)
                    : s.bookFlowRetryQueue(actions.retry),
              ),
            if (selected && owner.canCancelSelection)
              command(
                _QueueAction.cancel,
                Icons.cancel_outlined,
                s.bookFlowCancelSelected(actions.selected),
              ),
            if (!selected &&
                owner.view.ids.length >
                    actions.pause + actions.resume + actions.retry)
              PopupMenuItem(enabled: false, child: Text(s.bookFlowQueueReview)),
            if (compact)
              PopupMenuItem(
                value: (_QueueAction.storage, actions, owner.presented),
                child: Text(s.downloadStorageCleanup),
              ),
            if (!selected && owner.canSelect)
              PopupMenuItem(
                value: (_QueueAction.selectAll, actions, owner.presented),
                child: Text(s.selectAll),
              ),
            if (browsing && !filtered)
              PopupMenuItem(
                value: (_QueueAction.clear, actions, owner.presented),
                child: Text(s.downloadClearQueue),
              ),
          ],
        ),
    ];
  }

  Widget _filters(_QueueWindow owner) {
    final s = context.l10n;
    final view = owner.view;
    final reason = view.reason;
    String label(_FailureReason value) =>
        value.cause == null ? s.unknown : s.failure(value.cause!);
    if (view.selection.active) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (reason != null)
            Text(label(reason), maxLines: 2, overflow: TextOverflow.ellipsis),
          TextButton.icon(
            icon: const Icon(Icons.select_all_rounded),
            label: Text(s.selectAll),
            onPressed: owner._busy || !owner.canSelect
                ? null
                : () => owner.select(null, all: true),
          ),
        ],
      );
    }
    Widget chip(DownloadState? state, String title) {
      final count = state == null ? view.total : view.counts[state] ?? 0;
      return Padding(
        padding: const EdgeInsetsDirectional.only(end: Space.sm),
        child: ChoiceChip(
          selected: view.status == state,
          showCheckmark: false,
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title),
              const SizedBox(width: Space.xs),
              CountBadge(count),
            ],
          ),
          onSelected: owner._busy
              ? null
              : (selected) => owner.filter(selected ? state : null),
        ),
      );
    }

    final states = Row(
      children: [
        if (!view.searching)
          IconButton(
            tooltip: s.downloadSearch,
            onPressed: owner._busy ? null : () => owner.showSearch(true),
            icon: const Icon(Icons.search_rounded),
          ),
        Expanded(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            primary: false,
            child: Row(
              children: [
                chip(null, s.all),
                chip(DownloadState.failed, s.downloadFilterFailed),
                chip(DownloadState.paused, s.downloadFilterPaused),
                chip(DownloadState.queued, s.downloadFilterQueued),
              ],
            ),
          ),
        ),
      ],
    );
    if (view.status != DownloadState.failed ||
        (reason == null && view.failures.length < 2)) {
      return states;
    }
    final version = view.version;
    final reasons = <_FailureReason>{...view.failures.keys, ?reason};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        states,
        DropdownButton<_FailureReason?>(
          isExpanded: true,
          itemHeight: null,
          value: reason,
          hint: Text(s.bookFlowAllFailureReasons),
          items: [
            DropdownMenuItem(
              value: null,
              child: Text(s.bookFlowAllFailureReasons),
            ),
            for (final item in reasons)
              DropdownMenuItem(
                value: item,
                child: Row(
                  children: [
                    Expanded(child: Text(label(item))),
                    const SizedBox(width: Space.sm),
                    CountBadge(view.failures[item] ?? 0),
                  ],
                ),
              ),
          ],
          onChanged: owner._busy
              ? null
              : (next) {
                  if (version == view.version && next != reason) {
                    owner.filter(DownloadState.failed, reason: next);
                  }
                },
        ),
      ],
    );
  }

  Widget _body(_QueueWindow owner, _QueueBody body) {
    final s = context.l10n;
    final issue = body.problem == null ? null : s.problem(body.problem);
    final restart = body.restart != null;
    final retryLabel = restart ? s.bookFlowQueueRestart : s.refresh;
    Widget recovery() => FilledButton.tonalIcon(
      // A replaced restart must not inherit a press on its predecessor.
      key: ValueKey((body.restart, body.problem)),
      onPressed: body.busy || body.loading
          ? null
          : () => owner.retry(restart: body.restart),
      icon: body.loading
          ? const SizedBox.square(
              dimension: 18,
              child: LoadingSpinner(strokeWidth: 2),
            )
          : Icon(restart ? Icons.restart_alt_rounded : Icons.refresh_rounded),
      label: Text(retryLabel),
    );
    if (body.count == 0) {
      if (issue != null) {
        return EmptyPanel(
          title: s.downloadLoadFailed,
          message: issue,
          action: recovery(),
        );
      }
      if (body.loading) return const Center(child: LoadingSpinner());
      return EmptyPanel(
        title: s.downloadEmpty,
        message: s.downloadEmptyHint,
        illustration: const Mira(pose: MiraPose.sleeping, size: 112),
        action: OutlinedButton.icon(
          onPressed: body.busy ? null : () => _storage(owner),
          icon: const Icon(Icons.cleaning_services_outlined),
          label: Text(s.downloadStorageCleanup),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        final large = MediaQuery.textScalerOf(context).scale(14) > 20;
        final view = owner.view;
        final pin =
            issue == null &&
            view.ids.length > 1 &&
            view.current != null &&
            !view.filtered &&
            !view.searching &&
            !view.selection.active &&
            !large &&
            box.maxHeight >= 360;
        return Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight * .35),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.symmetric(horizontal: Space.md),
                child: _filters(owner),
              ),
            ),
            if (issue != null)
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * .35),
                child: SingleChildScrollView(
                  primary: false,
                  padding: const EdgeInsets.symmetric(horizontal: Space.md),
                  child: Semantics(
                    liveRegion: true,
                    child: Material(
                      color: Theme.of(context).colorScheme.errorContainer,
                      borderRadius: Space.control,
                      child: Padding(
                        padding: const EdgeInsets.all(Space.md),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              issue,
                              style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onErrorContainer,
                              ),
                            ),
                            const SizedBox(height: Space.sm),
                            recovery(),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: view.ids.isEmpty
                  ? Center(
                      child: SingleChildScrollView(
                        primary: false,
                        padding: const EdgeInsets.symmetric(
                          horizontal: Space.md,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (issue == null && !body.loading)
                              const Mira(pose: MiraPose.confused, size: 112),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                s.noResultsFound,
                                textAlign: TextAlign.center,
                              ),
                            ),
                            TextButton(
                              onPressed: body.busy
                                  ? null
                                  : () => owner.showSearch(false, reset: true),
                              child: Text(s.clearFilters),
                            ),
                          ],
                        ),
                      ),
                    )
                  : NotificationListener<ScrollNotification>(
                      onNotification: owner.scrolled,
                      child: ListView.builder(
                        controller: owner.scroll,
                        padding: const EdgeInsets.fromLTRB(
                          Space.md,
                          Space.sm,
                          Space.md,
                          Space.xl,
                        ),
                        itemCount: view.ids.length,
                        findChildIndexCallback: view.position,
                        addAutomaticKeepAlives: false,
                        itemBuilder: (context, index) {
                          if (index >= view.ids.length) return null;
                          final id = view.ids[index];
                          return Padding(
                            key: ValueKey(id),
                            padding: const EdgeInsets.only(bottom: Space.sm),
                            child: _QueueSlot(owner, id),
                          );
                        },
                      ),
                    ),
            ),
            if (pin)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Space.md,
                  vertical: Space.sm,
                ),
                child: _QueueSlot(owner, null),
              ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_sealed) return const Scaffold();
    final owner = _window!;
    final settings = ReadingScope.maybeOf(context);
    final canDownloaded =
        settings?.incognito == false &&
        context
                .dependOnInheritedWidgetOfExactType<DownloadScope>()
                ?.onOpenBook !=
            null;
    final canMedia = settings?.incognito == false;
    final tabs = <DownloadsTab>[
      DownloadsTab.queue,
      if (canDownloaded) DownloadsTab.downloaded,
      if (canMedia) DownloadsTab.media,
    ];
    final tab = tabs.contains(_tab) ? _tab : DownloadsTab.queue;
    final queue = ValueListenableBuilder<_QueueBody>(
      key: ObjectKey(owner),
      valueListenable: owner.body,
      builder: (_, state, _) => _body(owner, state),
    );
    final Widget pageBody;
    if (tab == DownloadsTab.media) {
      pageBody = buildOfflineMediaView(embedded: true);
    } else {
      final inner = tab == DownloadsTab.downloaded
          ? _DownloadedBooks(
              key: _saved,
              owner: owner,
              visible: _foreground && _visible,
            )
          : LayoutBuilder(
              builder: (context, box) => Column(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: box.maxHeight * .35),
                    child: SingleChildScrollView(
                      primary: false,
                      child: _BatchStatus(owner),
                    ),
                  ),
                  Expanded(child: queue),
                ],
              ),
            );
      pageBody = SafeArea(
        top: tabs.length <= 1,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: settings == null || !owner.artwork
                ? inner
                : BookCoverWindow(
                    revision: owner,
                    settings: settings,
                    child: inner,
                  ),
          ),
        ),
      );
    }
    final s = context.l10n;
    return ValueListenableBuilder<_QueueActions>(
      key: ObjectKey(owner),
      valueListenable: owner.actions,
      child: pageBody,
      builder: (context, actions, child) {
        final selecting = tab == DownloadsTab.queue && actions.selected != 0;
        final searching =
            tab == DownloadsTab.queue && actions.searching && !selecting;
        void close() {
          if (actions.busy) {
            owner.stopBatch();
            return;
          }
          if (selecting) {
            owner.select(null);
          } else if (searching) {
            owner.showSearch(false);
          }
        }

        return PopScope(
          canPop: !selecting && !searching,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) {
              close();
              return;
            }
            _leaving = true;
            _visible = false;
            owner.watch(false);
          },
          child: CallbackShortcuts(
            bindings: {
              if (tab == DownloadsTab.queue &&
                  actions.any &&
                  !actions.busy &&
                  !selecting &&
                  !searching) ...{
                const SingleActivator(
                  LogicalKeyboardKey.keyF,
                  control: true,
                ): () =>
                    owner.showSearch(true),
                const SingleActivator(
                  LogicalKeyboardKey.keyF,
                  meta: true,
                ): () =>
                    owner.showSearch(true),
              },
              if (selecting && !actions.busy) ...{
                const SingleActivator(
                  LogicalKeyboardKey.keyA,
                  control: true,
                ): () =>
                    owner.select(null, all: true),
                const SingleActivator(
                  LogicalKeyboardKey.keyA,
                  meta: true,
                ): () =>
                    owner.select(null, all: true),
              },
              if (selecting || searching)
                const SingleActivator(LogicalKeyboardKey.escape): close,
            },
            child: Focus(
              autofocus: true,
              skipTraversal: true,
              child: Scaffold(
                appBar: AppBar(
                  leading: selecting || searching
                      ? IconButton(
                          tooltip: selecting ? s.deselectAll : s.closeSearch,
                          icon: const Icon(Icons.close_rounded),
                          onPressed: actions.busy ? null : close,
                        )
                      : null,
                  title: searching
                      ? TextField(
                          controller: owner.search,
                          readOnly: actions.busy,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          maxLength: 160,
                          decoration: InputDecoration(
                            hintText: s.downloadSearch,
                            counterText: '',
                          ),
                          onChanged: owner.searchChanged,
                        )
                      : Text(
                          selecting
                              ? s.downloadSelectionCount(
                                  s.formatNumber(actions.selected),
                                )
                              : s.downloads,
                          overflow: TextOverflow.ellipsis,
                        ),
                  actions: switch (tab) {
                    DownloadsTab.queue => _actions(owner, actions),
                    DownloadsTab.downloaded => [
                      IconButton(
                        tooltip: s.refresh,
                        icon: const Icon(Icons.refresh_rounded),
                        onPressed: () => _saved.currentState?.refresh(),
                      ),
                      IconButton(
                        tooltip: s.downloadStorageCleanup,
                        icon: const Icon(Icons.cleaning_services_outlined),
                        onPressed: actions.busy ? null : () => _storage(owner),
                      ),
                    ],
                    DownloadsTab.media => [
                      IconButton(
                        tooltip: s.downloadStorageCleanup,
                        icon: const Icon(Icons.cleaning_services_outlined),
                        onPressed: actions.busy ? null : () => _storage(owner),
                      ),
                    ],
                  },
                  bottom:
                      tabs.length <= 1 || selecting || searching || actions.busy
                      ? null
                      : PreferredSize(
                          preferredSize: const Size.fromHeight(Space.target),
                          child: DefaultTabController(
                            key: ValueKey((tabs.length, tab)),
                            length: tabs.length,
                            initialIndex: tabs.indexOf(tab),
                            child: ReaderTabs(
                              fill: true,
                              tabs: [
                                for (final item in tabs)
                                  Tab(
                                    text: switch (item) {
                                      DownloadsTab.queue => s.downloadQueue,
                                      DownloadsTab.downloaded => s.downloaded,
                                      DownloadsTab.media => s.videoOffline,
                                    },
                                  ),
                              ],
                              onTap: (index) {
                                if (!_current(owner) || owner._busy) return;
                                final next = tabs[index];
                                setState(() => _tab = next);
                                owner.watch(next == DownloadsTab.queue);
                              },
                            ),
                          ),
                        ),
                ),
                body: child,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DownloadRow extends StatelessWidget {
  const _DownloadRow({
    super.key,
    required this.owner,
    required this.presented,
    required this.job,
    required this.progress,
    required this.rate,
    required this.book,
    required this.artwork,
    required this.active,
    required this.player,
  });
  final _QueueWindow owner;
  final _QueuePresentation Function() presented;
  final DownloadJob job;
  final ValueNotifier<DownloadJob?> progress;
  final ValueNotifier<int?> rate;
  final Book? book;
  final bool artwork;
  final bool active;
  final bool player;

  // Use fresh progress for controls without redirecting a gesture to a
  // replacement job while this slot is waiting for its next build.
  DownloadJob get _displayed {
    final next = progress.value;
    return next != null && _sameJob(job, next) ? next : job;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final service = owner.service;
    final strings = context.l10n;
    final verify = job.failure == DownloadFailure.verification;
    final selected = owner.view.selection.contains(job.bookId);
    final selecting = owner.view.selection.active;
    final select = player || owner._busy || !_selectableJob(job) && !selected
        ? null
        : () => owner.select(
            job.bookId,
            displayed: _displayed,
            shown: presented(),
            wasSelected: selected,
          );
    final paused = job.state == DownloadState.paused || verify;
    final retry = !verify && job.state == DownloadState.failed;
    final recovery =
        !player &&
        !selecting &&
        job.state == DownloadState.failed &&
        job.failure != null;
    final compact =
        !player &&
        (MediaQuery.sizeOf(context).width < 380 ||
            MediaQuery.textScalerOf(context).scale(14) > 20);
    final foreground = player
        ? colors.onPrimaryContainer
        : selected
        ? colors.onSecondaryContainer
        : colors.onSurface;
    final ink = player || selected ? foreground : colors.onSurfaceVariant;
    final width = player ? 32.0 : 44.0;
    final indicator = ExcludeSemantics(
      // The adjacent localized status already exposes the exact count.
      child: ListenableBuilder(
        listenable: progress,
        builder: (_, _) => LinearProgressIndicator(
          value: job.total > 0
              ? (_displayed.completed / job.total).clamp(0.0, 1.0)
              : 0.0,
          minHeight: player ? Space.xs : 6.0,
          borderRadius: Space.pill,
          color: job.state == DownloadState.failed
              ? colors.error
              : active
              ? colors.primary
              : colors.secondary,
        ),
      ),
    );
    final details =
        !player &&
            !selecting &&
            job.failure != DownloadFailure.changed &&
            context
                    .dependOnInheritedWidgetOfExactType<DownloadScope>()
                    ?.onOpenBook !=
                null &&
            ReadingScope.maybeOf(context)?.incognito == false
        ? IconButton(
            tooltip: strings.bookFlowOpenDetails(job.title),
            icon: const Icon(Icons.menu_book_outlined),
            onPressed: owner._busy
                ? null
                : () =>
                      owner.openDetails(context, _displayed, book, presented()),
          )
        : null;
    final toggle = selecting
        ? Checkbox(
            value: selected,
            onChanged: select == null ? null : (_) => select(),
          )
        : IconButton.filledTonal(
            tooltip: retry
                ? strings.retry
                : paused
                ? strings.resume
                : strings.pause,
            icon: Icon(
              retry
                  ? Icons.refresh_rounded
                  : paused
                  ? Icons.play_arrow_rounded
                  : Icons.pause_rounded,
            ),
            onPressed:
                owner._busy || (retry && !_eligible(job, _Transfer.retry))
                ? null
                : () => owner.one(
                    _displayed,
                    retry || paused
                        ? DownloadAction.resume
                        : DownloadAction.pause,
                    presented(),
                  ),
          );
    final cancel = selecting
        ? const SizedBox(width: Space.target)
        : IconButton(
            tooltip: strings.cancelDownload,
            icon: const Icon(Icons.close_rounded),
            onPressed: owner._busy
                ? null
                : () =>
                      owner.one(_displayed, DownloadAction.cancel, presented()),
          );
    final content = Padding(
      padding: const EdgeInsets.all(Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (artwork) ...[
                ExcludeSemantics(
                  child: book == null
                      ? SizedBox(
                          width: width,
                          height: width * Space.coverRatio,
                          child: ClipRRect(
                            borderRadius: Space.book,
                            child: MissingBookCover(seed: job.bookId),
                          ),
                        )
                      : BookCover(
                          book: book!,
                          library: service.library,
                          width: width,
                        ),
                ),
                const SizedBox(width: Space.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    MetadataLabel(
                      job.title,
                      maxLines: player ? 1 : 2,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: foreground,
                      ),
                    ),
                    const SizedBox(height: Space.xs),
                    ListenableBuilder(
                      listenable: progress,
                      builder: (_, _) => Text(
                        strings.jobProgress(_displayed, active: active),
                        maxLines: player ? 2 : null,
                        overflow: player ? TextOverflow.ellipsis : null,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: ink,
                        ),
                      ),
                    ),
                    if (job.state == DownloadState.queued)
                      ValueListenableBuilder<int?>(
                        valueListenable: rate,
                        builder: (_, value, _) => value == null
                            ? const SizedBox.shrink()
                            : Text(
                                strings.downloadLastRate(value),
                                maxLines: player ? 1 : null,
                                overflow: player ? TextOverflow.ellipsis : null,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: ink,
                                ),
                              ),
                      ),
                  ],
                ),
              ),
              if (!compact && details != null) details,
              if (!compact && !recovery) toggle,
              if (!player && !compact) cancel,
            ],
          ),
          if (compact)
            Row(
              children: [
                Expanded(child: indicator),
                const SizedBox(width: Space.sm),
                ?details,
                if (!recovery) toggle,
                cancel,
              ],
            )
          else ...[
            const SizedBox(height: Space.sm),
            indicator,
          ],
          if (job.failure case final failure? when !player) ...[
            const SizedBox(height: Space.sm),
            Material(
              color: verify ? colors.tertiaryContainer : colors.errorContainer,
              borderRadius: Space.control,
              child: Padding(
                padding: const EdgeInsets.all(Space.sm),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        strings.failure(failure),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: verify
                              ? colors.onTertiaryContainer
                              : colors.onErrorContainer,
                        ),
                      ),
                    ),
                    if (recovery && (verify || _eligible(job, _Transfer.retry)))
                      toggle,
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Semantics(
      container: true,
      selected: player ? null : selected,
      child: Material(
        color: player
            ? colors.primaryContainer
            : selected
            ? colors.secondaryContainer
            : active
            ? colors.surfaceContainerHigh
            : colors.surfaceContainerLow,
        borderRadius: Space.control,
        clipBehavior: Clip.antiAlias,
        elevation: player ? 2 : 0,
        child: player
            ? content
            : SelectionShortcut(
                selected: selected,
                onSelect: select,
                builder: (node) => InkWell(
                  focusNode: node,
                  onTap: select,
                  onLongPress: select,
                  child: content,
                ),
              ),
      ),
    );
  }
}
