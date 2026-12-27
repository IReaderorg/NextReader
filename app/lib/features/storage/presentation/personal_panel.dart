import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../app_services.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/input_prompt.dart';
import '../../../design/motion.dart' show LoadingBar;
import '../../../design/navigation.dart' show SectionHeader;
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../platform/text_share.dart';
import '../../../platform/validated_wifi.dart';
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../../security/security_controller.dart' show SecurityScope;
import '../domain/personal_sync.dart';
import '../domain/sync_config.dart';
import 'personal_schedule.dart';
import 'project_import.dart';

part 'personal_setup.dart';
part 'personal_recovery.dart';
part 'selected_recovery.dart';
part 'personal_bookmarks.dart';

String _error(AppStrings s, Object error) => switch (error) {
  PersonalFailure(:final issue) => switch (issue) {
    PersonalIssue.invalid => s.personalInvalid,
    PersonalIssue.account => s.personalAccount,
    PersonalIssue.network => s.cloudNetwork,
    PersonalIssue.schema => s.personalSchema,
    PersonalIssue.busy => s.cloudBusy,
    PersonalIssue.cancelled => s.cancelled,
    PersonalIssue.limit => s.cloudLimit,
    PersonalIssue.conflict => s.personalConflict,
    PersonalIssue.uncertain => s.personalUncertain,
    PersonalIssue.changed => s.cloudStale,
    PersonalIssue.storage => s.cloudStorage,
  },
  _ => s.cloudStorage,
};

Future<bool> disableAutomaticPersonalSync(
  BuildContext context, {
  required bool Function() current,
  required Future<bool> Function() confirm,
}) async {
  final store = AppServicesScope.maybeOf(context)?.personalSync;
  bool sameOwner() =>
      context.mounted &&
      current() &&
      identical(AppServicesScope.maybeOf(context)?.personalSync, store);
  try {
    final reviewed = await store?.load();
    if (!sameOwner() || !await confirm() || !sameOwner()) return false;
    if (store == null || reviewed == null) return true;
    final next = await store.load();
    if (!sameOwner()) return false;
    if (next.revision != reviewed.revision ||
        !samePersonalSyncScope(reviewed, next)) {
      throw const PersonalFailure(PersonalIssue.changed, 'disable');
    }
    await store.cancel();
    if (!sameOwner()) return false;
    if (reviewed.provider != PersonalProvider.disabled) {
      await store.activate(reviewed.revision, PersonalProvider.disabled);
    }
    if (!context.mounted || !sameOwner()) return false;
    notify(context, context.l10n.personalStopped);
    return true;
  } catch (error) {
    if (context.mounted && sameOwner()) {
      notify(context, _error(context.l10n, error));
    }
    return false;
  }
}

class PersonalSyncPanel extends StatefulWidget {
  const PersonalSyncPanel({super.key, required this.config, this.onChanged});
  final SyncConfig config;
  final VoidCallback? onChanged;

  @override
  State<PersonalSyncPanel> createState() => _PersonalSyncPanelState();
}

class _PersonalSyncPanelState extends State<PersonalSyncPanel>
    with WidgetsBindingObserver {
  PersonalSyncStore? _store;
  PersonalSyncState? _state;
  StreamSubscription<PersonalSyncState>? _events;
  bool _busy = false, _transfer = false, _hidden = false, _foreground = true;
  Record? _privacyScope;
  int? _coverSession;
  int _epoch = 0;
  int _loadId = 0;
  int _transferId = 0;
  ModalRoute<dynamic>? _reviewDialog;
  GlobalKey<_PersonalSetupState> _setupKey = GlobalKey<_PersonalSetupState>();
  PersonalFailure? _warning;
  Object? _failure;
  ({SyncContent content, bool increases})? _selectionDraft;
  bool _recovering = false;
  bool _bookmarkTransfer = false;
  bool _reviewingBooks = false;
  bool _retryRecovery = false;
  bool _retrySync = false;
  bool get _enabled => !_busy && !_hidden && _foreground;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final hidden = personalSyncHidden(context);
    final security = SecurityScope.maybeOf(context);
    final scope = (security, ReadingScope.maybeOf(context));
    final changedOwner = _privacyScope != null && _privacyScope != scope;
    final changedSession =
        _privacyScope != null && _coverSession != security?.coverSession;
    _privacyScope = scope;
    _coverSession = security?.coverSession;
    if (changedOwner || changedSession || (hidden && !_hidden)) {
      if (changedOwner) _setupKey = GlobalKey<_PersonalSetupState>();
      _selectionDraft = null;
      _cancel();
    }
    if ((_recovering || _bookmarkTransfer) &&
        _transfer &&
        !_reviewingBooks &&
        ModalRoute.isCurrentOf(context) == false) {
      _cancel();
    }
    _hidden = hidden;
    final store = AppServicesScope.maybeOf(context)?.personalSync;
    if (identical(_store, store)) return;
    if (_store != null) _cancel();
    unawaited(_events?.cancel());
    _store = store;
    _state = null;
    _selectionDraft = null;
    _retryRecovery = false;
    _retrySync = false;
    _warning = null;
    _failure = null;
    _events = store?.changes.listen((next) {
      if (identical(store, _store)) _accept(next);
    });
    if (store != null) unawaited(_load());
  }

  @override
  void didUpdateWidget(PersonalSyncPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.revision != widget.config.revision && _store != null) {
      _cancel();
      _state = null;
      _selectionDraft = null;
      _retryRecovery = false;
      _retrySync = false;
      _warning = null;
      _failure = null;
      unawaited(_load());
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _cancel();
    if (mounted) setState(() {});
  }

  void _cancel() {
    _epoch++;
    if (_recovering) _retryRecovery = true;
    if (_transfer) {
      _transfer = false;
      unawaited(_store?.cancel());
    }
    final dialog = _reviewDialog;
    _reviewDialog = null;
    if (dialog != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cancel();
    unawaited(_events?.cancel());
    super.dispose();
  }

  // Compare the reviewed fields too. Connection and account status can
  // change independently of a content selection.
  bool _reviewed(PersonalSyncState state) {
    final current = _state;
    return current != null &&
        state.revision == current.revision &&
        samePersonalSyncScope(state, current);
  }

  // Connection edits outside this panel need not have reached the stream
  // when a confirmation closes. Check the local snapshot before each fetch
  // and again before consuming the exact preview the user approved.
  Future<bool> _checkReview(
    PersonalSyncStore store,
    PersonalSyncState reviewed,
    bool Function() current,
    String operation,
  ) async {
    if (!current() || !identical(store, _store)) return false;
    final live = await store.load();
    if (!current() || !identical(store, _store)) return false;
    if (!_reviewed(live) ||
        live.pending != reviewed.pending ||
        live.bookmarkConflicts != reviewed.bookmarkConflicts) {
      throw PersonalFailure(PersonalIssue.changed, operation);
    }
    return true;
  }

  void _accept(PersonalSyncState next) {
    if (!mounted || next.revision < (_state?.revision ?? -1)) return;
    _loadId++;
    final previous = _state;
    // A status-only revision invalidates consent, but a failed preference
    // edit still belongs to this connection if its saved values are unchanged.
    if (previous == null || !samePersonalSyncScope(previous, next)) {
      _selectionDraft = null;
      _retrySync = false;
    }
    if ((_reviewDialog != null || _recovering || _reviewingBooks) &&
        (!_reviewed(next) ||
            previous?.pending != next.pending ||
            previous?.bookmarkConflicts != next.bookmarkConflicts)) {
      _cancel();
    }
    if (previous == null ||
        previous.provider != next.provider ||
        previous.destination != next.destination ||
        previous.supabaseUrl != next.supabaseUrl ||
        previous.webDavUrl != next.webDavUrl ||
        previous.sharedSignIn != next.sharedSignIn ||
        previous.connected != next.connected) {
      _setupKey = GlobalKey<_PersonalSetupState>();
    }
    if (previous?.provider != next.provider ||
        previous?.destination != next.destination ||
        previous?.sharedSignIn != next.sharedSignIn ||
        previous?.supabaseUrl != next.supabaseUrl ||
        previous?.webDavUrl != next.webDavUrl ||
        previous?.hasDrive != next.hasDrive ||
        next.provider == PersonalProvider.disabled ||
        !next.connected) {
      _warning = null;
      _retryRecovery = false;
    }
    setState(() {
      _state = next;
      _failure = null;
    });
  }

  Future<void> _load() async {
    final store = _store;
    if (store == null) return;
    final request = ++_loadId;
    try {
      final next = await store.load();
      if (request == _loadId && identical(store, _store)) _accept(next);
    } catch (error) {
      if (mounted && request == _loadId && identical(store, _store)) {
        setState(() => _failure = error);
      }
    }
  }

  Future<void> _act(
    Future<PersonalSyncState?> Function(PersonalSyncStore store) action, {
    bool transfer = false,
  }) async {
    final store = _store;
    if (!_enabled || store == null || personalSyncHidden(context)) return;
    final epoch = _epoch;
    final initial = _state;
    _loadId++;
    setState(() {
      _busy = true;
      _failure = null;
      if (transfer) _transferId++;
      _transfer = transfer;
    });
    try {
      final next = await action(store);
      if (next != null &&
          mounted &&
          epoch == _epoch &&
          identical(store, _store) &&
          (!transfer ||
              initial != null &&
                  _state != null &&
                  samePersonalSyncScope(initial, _state!) &&
                  samePersonalSyncScope(initial, next)) &&
          next.revision >= (_state?.revision ?? -1)) {
        if (transfer && !_bookmarkTransfer) {
          _warning = null;
          _retrySync = false;
        }
        _accept(next);
        if (transfer) {
          if (_bookmarkTransfer || next.applied > 0) widget.onChanged?.call();
          if (mounted &&
              epoch == _epoch &&
              !personalSyncHidden(context) &&
              ModalRoute.isCurrentOf(context) == true) {
            notify(
              context,
              _bookmarkTransfer
                  ? context.l10n.personalBookmarksApplied
                  : context.l10n.personalSummary(
                      context.l10n.formatNumber(next.applied),
                    ),
            );
            if (_bookmarkTransfer) await _load();
          }
        }
      }
    } catch (error) {
      if (!mounted || epoch != _epoch) return;
      if (transfer &&
          (initial == null ||
              _state == null ||
              !samePersonalSyncScope(initial, _state!))) {
        return;
      }
      final manual = transfer && !_recovering && !_bookmarkTransfer;
      if (error is PersonalFailure &&
          (error.issue == PersonalIssue.changed ||
              error.issue == PersonalIssue.account ||
              _bookmarkTransfer && error.issue == PersonalIssue.conflict)) {
        await _load();
      }
      if (!mounted || epoch != _epoch) return;
      if (transfer &&
          (initial == null ||
              _state == null ||
              !samePersonalSyncScope(initial, _state!))) {
        return;
      }
      setState(() {
        if (_recovering &&
            initial != null &&
            _state != null &&
            samePersonalSyncScope(initial, _state!)) {
          _retryRecovery = true;
        }
        if (manual && error is PersonalFailure) {
          _retrySync = switch (error.issue) {
            PersonalIssue.network ||
            PersonalIssue.busy ||
            PersonalIssue.changed ||
            PersonalIssue.conflict ||
            PersonalIssue.uncertain => true,
            _ => false,
          };
        }
        if (manual &&
            error is PersonalFailure &&
            (error.issue == PersonalIssue.conflict ||
                error.issue == PersonalIssue.uncertain ||
                error.issue == PersonalIssue.changed && _warning == null)) {
          _warning = error;
        } else {
          _failure = error;
        }
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _transfer = false;
          _recovering = false;
          _bookmarkTransfer = false;
        });
      }
    }
  }

  String _title(AppStrings s, PersonalProvider provider) => switch (provider) {
    PersonalProvider.disabled => s.disabled,
    PersonalProvider.supabase => s.providersPersonal,
    PersonalProvider.drive => s.providersDrive,
    PersonalProvider.webDav => s.providersDav,
  };

  List<String> _triggers(AppStrings s, SyncContent content) => [
    if (content.launch) s.personalLaunch,
    if (content.changes) s.personalChanges,
    if (content.wifi && content.automatic) s.personalWifi,
  ];

  String _selection(
    AppStrings s,
    SyncContent content, {
    bool schedule = true,
  }) => [
    if (content.books) s.personalBooks,
    if (content.chapters) s.personalChapters,
    if (content.content) s.personalText,
    if (content.progress) s.personalProgress,
    if (content.tracking) s.personalTracking,
    if (content.reader) s.readerSettings,
    if (schedule) ..._triggers(s, content),
  ].map((label) => '• $label').join('\n');

  Future<bool> _consent(
    PersonalSyncState state,
    SyncContent value,
    bool automatic,
  ) async {
    if (!_enabled ||
        _reviewDialog != null ||
        !_reviewed(state) ||
        !_connected(state) ||
        personalSyncHidden(context) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    if (_setupKey.currentState?._dirty == true) {
      notify(context, context.l10n.libraryCareProjectDraft);
      return false;
    }
    final epoch = _epoch;
    final revision = widget.config.revision;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    bool valid() =>
        mounted &&
        _enabled &&
        epoch == _epoch &&
        revision == widget.config.revision &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.coverSession == session &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        !personalSyncHidden(context) &&
        _reviewed(state) &&
        _state?.pending == state.pending &&
        _state?.bookmarkConflicts == state.bookmarkConflicts &&
        _setupKey.currentState?._dirty != true;
    if (!valid()) return false;
    final s = context.l10n;
    final destination = state.provider == PersonalProvider.drive
        ? s.providersDrive
        : state.destination;
    final approved = await confirmReaderAction(
      context,
      automatic ? s.personalAutomatic : s.syncNow,
      [
        if (_warning case final warning?) _error(s, warning),
        if (state.pending) s.libraryCarePersonalPending,
        s.personalConsent(destination),
        _selection(s, value, schedule: automatic),
        if (state.provider == PersonalProvider.supabase) s.personalRls,
        if (value.reader) s.personalReaderHint,
      ].join('\n\n'),
      action: automatic ? s.save : s.syncNow,
      onRoute: (route) {
        if (valid()) {
          if (route.isCurrent) _reviewDialog = route;
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (route.isActive) route.navigator?.removeRoute(route);
          });
        }
      },
    );
    _reviewDialog = null;
    return mounted &&
        approved &&
        valid() &&
        ModalRoute.isCurrentOf(context) == true;
  }

  Future<void> _recover(PersonalSyncState state) async {
    final Object? store = _store;
    final epoch = _epoch;
    final revision = widget.config.revision;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    final page = ModalRoute.of(context);
    if (_setupKey.currentState?._dirty == true) {
      notify(context, context.l10n.libraryCareProjectDraft);
      return;
    }
    bool valid() =>
        mounted &&
        epoch == _epoch &&
        revision == widget.config.revision &&
        identical(store, _store) &&
        page?.isActive == true &&
        identical(reading, ReadingScope.maybeOf(context)) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        session == security?.coverSession &&
        _foreground &&
        !_hidden &&
        _selectionDraft == null &&
        _setupKey.currentState?._dirty != true &&
        !personalSyncHidden(context) &&
        _reviewed(state) &&
        state.pending == _state?.pending &&
        state.bookmarkConflicts == _state?.bookmarkConflicts &&
        _state?.connected == true &&
        _state?.content.books == true;
    bool current() => valid() && page?.isCurrent == true;
    void reviewRoute(ModalRoute<dynamic> route) {
      if (valid()) {
        if (route.isCurrent) _reviewDialog = route;
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator?.removeRoute(route);
        });
      }
    }

    if (!_enabled ||
        _reviewDialog != null ||
        _selectionDraft != null ||
        store is! RecoveryStore ||
        !current() ||
        state.provider == PersonalProvider.disabled ||
        kIsWeb && state.provider == PersonalProvider.webDav) {
      return;
    }
    final s = context.l10n;
    // Keep connection URLs in the scope comparison, out of the book review.
    final destination =
        state.provider == PersonalProvider.supabase && state.sharedSignIn
        ? s.recoverySharedAccount
        : s.recoveryConnectedAccount(_title(s, state.provider));
    final scope = state.content.copyWith(
      tracking: false,
      reader: false,
      launch: false,
      changes: false,
    );
    final selection = _selection(s, scope, schedule: false);
    final approved = await confirmReaderAction(
      context,
      s.personalRecoveryTitle,
      [
        s.personalRecoveryFetch(destination),
        selection,
        s.personalRecoveryScope,
        if (state.provider == PersonalProvider.supabase && state.pending)
          s.libraryCarePersonalChoices,
        s.personalRecoveryPendingHint,
      ].join('\n\n'),
      action: s.personalRecoveryPreview,
      onRoute: reviewRoute,
    );
    _reviewDialog = null;
    if (!approved || !mounted || !current() || !_enabled) return;
    await _act((syncStore) async {
      _recovering = true;
      _retryRecovery = false;
      if (!await _checkReview(syncStore, state, current, 'recover') ||
          !current()) {
        return null;
      }
      final selectedStore = store is SelectedRecoveryStore ? store : null;
      final options = await selectedStore?.recoveryOptions(state);
      if (!mounted || !current()) return null;
      final PersonalRecovery preview;
      final choices = options == null
          ? const <PersonalRecoveryBook>[]
          : _recoveryChoices(options);
      List<int>? slots;
      try {
        if (options != null) {
          preview = options.preview;
          _reviewingBooks = true;
          if (choices.isEmpty) {
            await _reviewRecovery(
              context,
              preview,
              destination,
              selection,
              reviewRoute,
            );
            return null;
          }
          slots = await _selectRecovery(
            context,
            (preview: preview, choices: choices),
            destination,
            selection,
            reviewRoute,
            valid,
          );
          if (slots == null || slots.isEmpty) return null;
        } else {
          preview = await store.recoverMissing(state);
          if (!mounted || !current()) return null;
          _retryRecovery =
              preview.previewId.isEmpty && preview.added + preview.pending > 0;
          _reviewingBooks = true;
          if (!await _reviewRecovery(
            context,
            preview,
            destination,
            selection,
            reviewRoute,
          )) {
            return null;
          }
          if (preview.previewId.isEmpty ||
              preview.added + preview.pending == 0) {
            return null;
          }
        }
      } finally {
        _reviewingBooks = false;
        _reviewDialog = null;
      }
      if (!mounted || !current()) return null;
      if (!await _checkReview(syncStore, state, current, 'recover') ||
          !current()) {
        return null;
      }
      if (options != null && !listEquals(choices, options.choices)) {
        throw const PersonalFailure(PersonalIssue.changed, 'recover');
      }
      final result = options == null
          ? await store.recoverMissing(state, previewId: preview.previewId)
          : await selectedStore!.recoverSelected(
              state,
              previewId: preview.previewId,
              slots: slots!,
            );
      if (!mounted || !current()) return null;
      _recovering = false;
      if (result.added > 0 || result.pending > 0) widget.onChanged?.call();
      if (mounted && current()) {
        notify(
          context,
          context.l10n.personalRecoveryDone(result.added, result.pending),
        );
        await _load();
      }
      return null;
    }, transfer: true);
  }

  Future<void> _sync(PersonalSyncState state) async {
    final settings = ReadingScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final epoch = _epoch;
    bool current() =>
        mounted &&
        epoch == _epoch &&
        !_hidden &&
        _foreground &&
        _selectionDraft == null &&
        _setupKey.currentState?._dirty != true &&
        !personalSyncHidden(context) &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(settings, ReadingScope.maybeOf(context)) &&
        identical(security, SecurityScope.maybeOf(context)) &&
        session == security?.coverSession &&
        _state != null &&
        samePersonalSyncScope(state, _state!);
    bool reviewed() =>
        current() &&
        _reviewed(state) &&
        state.pending == _state?.pending &&
        state.bookmarkConflicts == _state?.bookmarkConflicts;
    if (_selectionDraft != null ||
        !await _consent(state, state.content, false) ||
        !reviewed() ||
        !_enabled) {
      return;
    }
    await _act((store) async {
      if (!await _checkReview(store, state, reviewed, 'sync') || !reviewed()) {
        return null;
      }
      return performPersonalSync(
        store,
        state,
        SyncTrigger.manual,
        settings,
        current,
        latestRevision: () => _state?.revision ?? state.revision,
      );
    }, transfer: true);
  }

  Future<void> _select(
    PersonalSyncState state,
    SyncContent next, {
    bool increases = false,
  }) async {
    if (next.automatic && increases && !await _consent(state, next, true)) {
      return;
    }
    if (!mounted ||
        !_enabled ||
        !_reviewed(state) ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final epoch = _epoch;
    await _act((store) => store.select(state, next));
    if (!mounted ||
        epoch != _epoch ||
        _state == null ||
        !samePersonalSyncScope(state, _state!)) {
      return;
    }
    setState(() {
      _selectionDraft = _failure == null
          ? null
          : (content: next, increases: increases);
    });
  }

  Widget _reviewAreas(PersonalSyncState state) {
    final s = context.l10n;
    final selection = _selection(s, state.content, schedule: false);
    return ExpansionTile(
      key: ValueKey((state.destination, state.sharedSignIn)),
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(s.libraryCarePersonalReview),
      children: [
        if (state.pending) ...[
          Text(s.libraryCarePersonalPending),
          const SizedBox(height: Space.sm),
        ],
        Text(selection.isEmpty ? s.libraryCarePersonalNoAreas : selection),
        if (state.content.reader) Text(s.personalReaderHint),
        if (_store is RecoveryStore) ...[
          const SizedBox(height: Space.sm),
          Text(s.libraryCarePersonalChoices),
        ],
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: _enabled ? _load : null,
            icon: const Icon(Icons.refresh_rounded),
            label: Text(s.refresh),
          ),
        ),
      ],
    );
  }

  String _draftSummary(AppStrings s, SyncContent content) {
    final selected = _selection(s, content, schedule: false);
    return [
      selected.isEmpty ? s.libraryCarePersonalNoAreas : selected,
      if (content.automatic) ..._triggers(s, content) else s.optionsManual,
      if (!content.automatic && content.wifi) s.personalWifi,
    ].join('\n');
  }

  bool _connected(PersonalSyncState state) =>
      state.provider != PersonalProvider.disabled &&
      state.connected &&
      !(kIsWeb && state.provider == PersonalProvider.webDav);

  Widget _status(PersonalSyncState state) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final last = state.lastSynced;
    final formats = MaterialLocalizations.of(context);
    final connected = _connected(state);
    final transferId = _transferId;
    final disabled = state.provider == PersonalProvider.disabled;
    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              s.personalStatus(_title(s, state.provider)),
              style: theme.textTheme.titleMedium,
            ),
            if (!_hidden && disabled) Text(s.libraryCarePersonalLocalOnly),
            if (!_hidden &&
                !disabled &&
                state.destination.startsWith('https://'))
              Text(state.destination, textDirection: TextDirection.ltr),
            if (connected && !_hidden)
              Text(
                state.content.automatic
                    ? _triggers(s, state.content).join('\n')
                    : s.optionsManual,
              ),
            if (last != null && !_hidden && connected)
              Text(
                s.cloudLastSync(
                  '${formats.formatMediumDate(last)} ${formats.formatTimeOfDay(TimeOfDay.fromDateTime(last))}',
                ),
              ),
            if (!connected && state.provider != PersonalProvider.disabled)
              Text(
                kIsWeb && state.provider == PersonalProvider.webDav
                    ? s.davNative
                    : s.personalConnect,
              ),
            if (!_hidden && state.pending)
              Semantics(
                liveRegion: true,
                child: Text(
                  s.personalPending,
                  style: theme.textTheme.titleSmall,
                ),
              ),
            if (_hidden) Text(s.personalPaused),
            if (connected && !_hidden) _reviewAreas(state),
            if (!_hidden && _warning != null)
              Semantics(
                liveRegion: true,
                child: Card(
                  color: theme.colorScheme.errorContainer,
                  margin: const EdgeInsets.symmetric(vertical: Space.sm),
                  child: Padding(
                    padding: const EdgeInsets.all(Space.md),
                    child: Text(
                      _error(s, _warning!),
                      style: TextStyle(
                        color: theme.colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              ),
            if (connected && !_hidden && state.content.chapters)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.bookmarks_outlined),
                title: Text(s.personalBookmarks),
                subtitle: Text(
                  _store is! BookmarkReviewStore
                      ? s.personalBookmarksUnavailable
                      : state.bookmarkConflicts > 0
                      ? s.personalBookmarksHeld(state.bookmarkConflicts)
                      : s.personalBookmarksHint,
                ),
                onTap:
                    _enabled &&
                        _selectionDraft == null &&
                        _store is BookmarkReviewStore
                    ? () => _compareBookmarks(state)
                    : null,
              ),
            if (connected &&
                !_hidden &&
                state.provider != PersonalProvider.disabled &&
                _store is RecoveryStore)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.restore_rounded),
                title: Text(s.personalRecoveryTitle),
                subtitle: Text(
                  !state.content.books
                      ? s.personalRecoveryEnable
                      : _retryRecovery
                      ? s.libraryCareRecoveryAgain
                      : s.personalRecoveryHint,
                ),
                onTap:
                    _enabled && state.content.books && _selectionDraft == null
                    ? () => _recover(state)
                    : null,
              ),
            if (connected && !_hidden)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.icon(
                  onPressed: _transfer
                      ? () {
                          if (mounted &&
                              _transfer &&
                              transferId == _transferId) {
                            setState(_cancel);
                          }
                        }
                      : _enabled && _selectionDraft == null
                      ? () => _sync(state)
                      : null,
                  icon: Icon(
                    _transfer ? Icons.close_rounded : Icons.sync_rounded,
                  ),
                  label: Text(
                    _transfer
                        ? s.cancel
                        : _retrySync
                        ? s.libraryCareReviewRetry
                        : s.syncNow,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _switch(
    String title,
    String detail,
    bool selected,
    ValueChanged<bool>? changed,
  ) => SwitchListTile(
    title: Text(title),
    subtitle: detail.isEmpty ? null : Text(detail),
    value: selected,
    onChanged: _enabled && _selectionDraft == null ? changed : null,
  );

  List<Widget> _preferences(PersonalSyncState state) {
    final s = context.l10n;
    final selected = state.content;
    void change(SyncContent next, bool more) =>
        unawaited(_select(state, next, increases: more));
    return [
      SectionHeader(s.personalContent),
      SettingsGroup(
        children: [
          _switch(
            s.personalBooks,
            s.personalBooksHint,
            selected.books,
            (v) => change(selected.copyWith(books: v), v),
          ),
          _switch(
            s.personalChapters,
            s.personalChaptersHint,
            selected.chapters,
            (v) => change(selected.copyWith(chapters: v), v),
          ),
          _switch(
            s.personalText,
            s.personalTextHint,
            selected.content,
            selected.chapters
                ? (v) => change(selected.copyWith(content: v), v)
                : null,
          ),
          _switch(
            s.personalProgress,
            s.personalProgressHint,
            selected.progress,
            (v) => change(selected.copyWith(progress: v), v),
          ),
          _switch(
            s.personalTracking,
            s.personalTrackingHint,
            selected.tracking,
            (v) => change(selected.copyWith(tracking: v), v),
          ),
          if (ReadingScope.maybeOf(context) != null)
            _switch(
              s.readerSettings,
              s.personalReaderHint,
              selected.reader,
              (v) => change(selected.copyWith(reader: v), v),
            ),
        ],
      ),
      SectionHeader(s.personalSettings),
      SettingsGroup(
        children: [
          _switch(
            s.personalLaunch,
            '',
            selected.launch,
            state.connected || selected.launch
                ? (v) => change(selected.copyWith(launch: v), v)
                : null,
          ),
          _switch(
            s.personalChanges,
            s.personalChangesHint,
            selected.changes,
            state.connected || selected.changes
                ? (v) => change(selected.copyWith(changes: v), v)
                : null,
          ),
          _switch(
            s.personalWifi,
            supportsValidatedWifi
                ? s.personalWifiHint
                : s.trackingExtraUnsupported,
            selected.wifi,
            supportsValidatedWifi || selected.wifi
                ? (v) => change(selected.copyWith(wifi: v), !v)
                : null,
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final s = context.l10n;
    if (_store == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (state != null) _status(state),
        if (_busy || state == null && _failure == null) const LoadingBar(),
        if (_failure case final failure? when !_hidden)
          Semantics(
            liveRegion: true,
            child: ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text(_error(s, failure)),
              trailing: IconButton(
                tooltip: s.refresh,
                onPressed: _enabled ? _load : null,
                icon: const Icon(Icons.refresh),
              ),
            ),
          ),
        if (state != null && !_hidden) ...[
          if (_selectionDraft case final draft?) ...[
            Semantics(
              liveRegion: true,
              child: Text(
                s.libraryCarePersonalUnsaved,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Text(_draftSummary(s, draft.content)),
            Wrap(
              spacing: Space.sm,
              children: [
                FilledButton.tonal(
                  onPressed: _enabled
                      ? () {
                          if (!_enabled || _selectionDraft != draft) return;
                          unawaited(
                            _select(
                              state,
                              draft.content,
                              increases: draft.increases,
                            ),
                          );
                        }
                      : null,
                  child: Text(s.retry),
                ),
                TextButton(
                  onPressed: _enabled
                      ? () {
                          if (!mounted ||
                              !_enabled ||
                              _selectionDraft != draft) {
                            return;
                          }
                          setState(() {
                            _selectionDraft = null;
                            _failure = null;
                          });
                        }
                      : null,
                  child: Text(s.libraryCareTrackingDiscard),
                ),
              ],
            ),
          ],
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.md),
            child: Text(s.personalScope),
          ),
          _PersonalSetup(
            key: _setupKey,
            session: _epoch,
            state: state,
            config: widget.config,
            enabled: _enabled,
            act: _act,
          ),
          if (state.provider != PersonalProvider.disabled)
            ..._preferences(state),
        ],
        const SizedBox(height: Space.lg),
      ],
    );
  }
}
