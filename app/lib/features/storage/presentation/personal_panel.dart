import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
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
import '../domain/personal_sync.dart';
import '../domain/sync_config.dart';
import 'personal_schedule.dart';

part 'personal_setup.dart';
part 'personal_recovery.dart';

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

Future<bool> disableAutomaticPersonalSync(BuildContext context) async {
  final store = AppServicesScope.maybeOf(context)?.personalSync;
  if (store == null) return true;
  try {
    await store.cancel();
    final state = await store.load();
    if (state.provider != PersonalProvider.disabled) {
      await store.activate(state.revision, PersonalProvider.disabled);
    }
    if (context.mounted) notify(context, context.l10n.personalStopped);
    return true;
  } catch (error) {
    if (context.mounted) notify(context, _error(context.l10n, error));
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
  int _epoch = 0;
  ModalRoute<dynamic>? _recoveryDialog;
  Object? _failure;
  bool get _enabled => !_busy && !_hidden && _foreground;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final hidden = personalSyncHidden(context);
    if (hidden && !_hidden) _cancel();
    _hidden = hidden;
    final store = AppServicesScope.maybeOf(context)?.personalSync;
    if (_store == store) return;
    if (_store != null) _cancel();
    unawaited(_events?.cancel());
    _store = store;
    _state = null;
    _events = store?.changes.listen(_accept);
    if (store != null) unawaited(_load());
  }

  @override
  void didUpdateWidget(PersonalSyncPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.revision != widget.config.revision && _store != null) {
      if (_recoveryDialog != null) _cancel();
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
    if (_transfer) unawaited(_store?.cancel());
    final dialog = _recoveryDialog;
    _recoveryDialog = null;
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

  void _accept(PersonalSyncState next) {
    if (!mounted || next.revision < (_state?.revision ?? -1)) return;
    if (_recoveryDialog != null &&
        (next.revision != _state?.revision ||
            next.provider != _state?.provider ||
            next.destination != _state?.destination ||
            !next.connected ||
            !next.content.books)) {
      _cancel();
    }
    setState(() {
      _state = next;
      _failure = null;
    });
  }

  Future<void> _load() async {
    final store = _store;
    if (store == null) return;
    try {
      final next = await store.load();
      if (store == _store) _accept(next);
    } catch (error) {
      if (mounted && store == _store) setState(() => _failure = error);
    }
  }

  Future<void> _act(
    Future<PersonalSyncState?> Function(PersonalSyncStore store) action, {
    bool transfer = false,
  }) async {
    final store = _store;
    if (!_enabled || store == null) return;
    final epoch = _epoch;
    setState(() {
      _busy = true;
      _failure = null;
      _transfer = transfer;
    });
    try {
      final next = await action(store);
      if (next != null && mounted && epoch == _epoch) {
        _accept(next);
        if (transfer) {
          if (next.applied > 0) widget.onChanged?.call();
          if (mounted) {
            notify(
              context,
              context.l10n.personalSummary(next.applied.toString()),
            );
          }
        }
      }
    } catch (error) {
      if (!mounted || epoch != _epoch) return;
      if (error is PersonalFailure && error.issue == PersonalIssue.changed) {
        await _load();
      }
      if (mounted) setState(() => _failure = error);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _transfer = false;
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

  String _selection(AppStrings s, SyncContent content) => [
    if (content.books) s.personalBooks,
    if (content.chapters) s.personalChapters,
    if (content.content) s.personalText,
    if (content.progress) s.personalProgress,
    if (content.tracking) s.personalTracking,
    if (content.reader) s.readerSettings,
    if (content.launch) s.personalLaunch,
    if (content.changes) s.personalChanges,
    if (content.wifi && content.automatic) s.personalWifi,
  ].map((label) => '• $label').join('\n');

  Future<bool> _consent(
    PersonalSyncState state,
    SyncContent value,
    bool automatic,
  ) {
    final s = context.l10n;
    final destination = state.provider == PersonalProvider.drive
        ? s.providersDrive
        : state.destination;
    return confirmReaderAction(
      context,
      automatic ? s.personalAutomatic : s.syncNow,
      [
        s.personalConsent(destination),
        _selection(s, value),
        if (state.provider == PersonalProvider.supabase) s.personalRls,
        if (value.reader) s.personalReaderHint,
      ].join('\n\n'),
      action: automatic ? s.save : s.syncNow,
    );
  }

  Future<void> _recover(PersonalSyncState state) async {
    final Object? store = _store;
    final epoch = _epoch;
    final revision = widget.config.revision;
    bool current() =>
        mounted &&
        epoch == _epoch &&
        revision == widget.config.revision &&
        identical(store, _store) &&
        _foreground &&
        !_hidden &&
        ModalRoute.of(context)?.isCurrent == true &&
        !personalSyncHidden(context) &&
        _state?.revision == state.revision &&
        _state?.provider == state.provider &&
        _state?.destination == state.destination &&
        _state?.connected == true &&
        _state?.content.books == true;
    if (!_enabled ||
        store is! RecoveryStore ||
        !current() ||
        state.provider == PersonalProvider.disabled ||
        kIsWeb && state.provider == PersonalProvider.webDav) {
      return;
    }
    final s = context.l10n;
    final destination = state.provider == PersonalProvider.drive
        ? s.providersDrive
        : state.destination;
    final scope = state.content.copyWith(
      tracking: false,
      reader: false,
      launch: false,
      changes: false,
    );
    final approved = await confirmReaderAction(
      context,
      s.personalRecoveryTitle,
      [
        s.personalRecoveryFetch(destination),
        _selection(s, scope),
        s.personalRecoveryScope,
        s.personalRecoveryPendingHint,
      ].join('\n\n'),
      action: s.personalRecoveryPreview,
      onRoute: (route) => _recoveryDialog = route,
    );
    _recoveryDialog = null;
    if (!approved || !mounted || !current() || !_enabled) return;
    await _act((_) async {
      final preview = await store.recoverMissing(state);
      if (!mounted || !current()) return null;
      final apply = await _reviewRecovery(
        context,
        preview,
        destination,
        (route) => _recoveryDialog = route,
      );
      _recoveryDialog = null;
      if (!mounted ||
          !apply ||
          !current() ||
          preview.previewId.isEmpty ||
          preview.added + preview.pending == 0) {
        return null;
      }
      final result = await store.recoverMissing(
        state,
        previewId: preview.previewId,
      );
      if (!mounted || !identical(store, _store)) return null;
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
    if (!await _consent(state, state.content, false) || !mounted || !_enabled) {
      return;
    }
    final settings = ReadingScope.maybeOf(context);
    final epoch = _epoch;
    await _act(
      (store) => performPersonalSync(
        store,
        state,
        SyncTrigger.manual,
        settings,
        () => mounted && epoch == _epoch && !_hidden && _foreground,
      ),
      transfer: true,
    );
  }

  Future<void> _select(
    PersonalSyncState state,
    SyncContent next, {
    bool increases = false,
  }) async {
    if (next.automatic && increases && !await _consent(state, next, true)) {
      return;
    }
    if (mounted) await _act((store) => store.select(state, next));
  }

  Widget _status(PersonalSyncState state) {
    final s = context.l10n;
    final theme = Theme.of(context);
    final last = state.lastSynced;
    final formats = MaterialLocalizations.of(context);
    final connected =
        state.connected &&
        !(kIsWeb && state.provider == PersonalProvider.webDav);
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
            if (state.destination.startsWith('https://'))
              Text(
                state.destination,
                textDirection: TextDirection.ltr,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            if (last != null)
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
            if (connected && state.pending) Text(s.personalPending),
            if (_hidden) Text(s.personalPaused),
            if (connected &&
                !_hidden &&
                state.provider != PersonalProvider.disabled &&
                _store is RecoveryStore)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.restore_rounded),
                title: Text(s.personalRecoveryTitle),
                subtitle: Text(
                  state.content.books
                      ? s.personalRecoveryHint
                      : s.personalRecoveryEnable,
                ),
                onTap: _enabled && state.content.books
                    ? () => _recover(state)
                    : null,
              ),
            if (connected)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.icon(
                  onPressed: _transfer
                      ? _cancel
                      : _enabled
                      ? () => _sync(state)
                      : null,
                  icon: Icon(
                    _transfer ? Icons.close_rounded : Icons.sync_rounded,
                  ),
                  label: Text(_transfer ? s.cancel : s.syncNow),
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
    onChanged: _enabled ? changed : null,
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
        if (_failure case final failure?)
          ListTile(
            leading: const Icon(Icons.error_outline),
            title: Text(_error(s, failure)),
            trailing: IconButton(
              tooltip: s.refresh,
              onPressed: _load,
              icon: const Icon(Icons.refresh),
            ),
          ),
        if (state != null && !_hidden) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.md),
            child: Text(s.personalScope),
          ),
          _PersonalSetup(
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
