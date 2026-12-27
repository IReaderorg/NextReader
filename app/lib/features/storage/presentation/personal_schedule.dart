import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

import '../../../app_services.dart';
import '../../../design/controls.dart' show notify;
import '../../../l10n/app_strings.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../settings.dart';
import '../../reader/domain/bilingual.dart' show ReaderPreset;
import '../../security/security_controller.dart';
import '../domain/personal_sync.dart';

bool personalSyncHidden(BuildContext context) {
  final security = SecurityScope.maybeOf(context);
  return ReadingScope.maybeOf(context)?.incognito == true ||
      security?.sealed == true ||
      security?.session.adultLocked == true;
}

// A successful transfer can advance the revision without changing consent.
// Compare the visible destination and permissions before applying its reader
// preferences or starting any queued work.
bool samePersonalSyncScope(PersonalSyncState a, PersonalSyncState b) =>
    a.provider == b.provider &&
    a.destination == b.destination &&
    a.connected == b.connected &&
    a.sharedSignIn == b.sharedSignIn &&
    a.supabaseUrl == b.supabaseUrl &&
    a.webDavUrl == b.webDavUrl &&
    a.hasDrive == b.hasDrive &&
    a.content.books == b.content.books &&
    a.content.chapters == b.content.chapters &&
    a.content.content == b.content.content &&
    a.content.progress == b.content.progress &&
    a.content.tracking == b.content.tracking &&
    a.content.reader == b.content.reader &&
    a.content.launch == b.content.launch &&
    a.content.changes == b.content.changes &&
    a.content.wifi == b.content.wifi;

ReaderSnapshot _reader(ReadingPreferences settings) => (
  size: settings.size.round(),
  lineHeight: (settings.size * settings.leading).round(),
  gap: settings.paragraphSpace.round(),
  indent: settings.readerOptions.paragraphIndent,
  immersive: settings.readerOptions.immersiveMode,
);

Future<PersonalSyncState> performPersonalSync(
  PersonalSyncStore store,
  PersonalSyncState state,
  SyncTrigger trigger,
  ReadingPreferences? settings,
  bool Function() current, {
  int Function()? latestRevision,
}) async {
  final before = state.content.reader && settings != null
      ? _reader(settings)
      : null;
  final gap = settings?.readerOptions.paragraphGap;
  final result = await store.sync(state, trigger, before);
  final incoming = result.reader;
  bool canApply() =>
      current() &&
      result.revision >= state.revision &&
      result.revision >= (latestRevision?.call() ?? state.revision) &&
      samePersonalSyncScope(state, result);
  // Do not change the page underneath an edit made during a request.
  if (before != null &&
      settings != null &&
      incoming != null &&
      canApply() &&
      settings.readerOptions.paragraphGap == gap &&
      before == _reader(settings)) {
    final size = ReaderPreset.boundedSize(incoming.size.toDouble());
    final height =
        ReaderPreset.boundedLine(incoming.lineHeight.toDouble(), size) / size;
    await settings.update(size: size, leading: height);
    if (!canApply()) return result;
    final options = settings.readerOptions;
    // Automatic spacing depends on font size. Compare the actual option,
    // not its computed height after the first write.
    if (options.paragraphGap != gap ||
        options.paragraphIndent != before.indent ||
        options.immersiveMode != before.immersive) {
      return result;
    }
    await settings.saveReaderOptions(
      options.copyWith(
        paragraphGap: incoming.gap,
        paragraphIndent: incoming.indent,
        immersiveMode: incoming.immersive,
      ),
    );
  }
  return result;
}

/// One cheap local status read after startup. Only an opted-in, foreground
/// window schedules further work. The Rust owner coalesces writes and gates IO.
class PersonalSyncSchedule extends StatefulWidget {
  const PersonalSyncSchedule({
    super.key,
    required this.onChanged,
    required this.child,
  });
  final Widget child;
  final VoidCallback onChanged;

  @override
  State<PersonalSyncSchedule> createState() => _PersonalSyncScheduleState();
}

class _PersonalSyncScheduleState extends State<PersonalSyncSchedule>
    with WidgetsBindingObserver {
  PersonalSyncStore? _store;
  PersonalSyncState? _status;
  ReadingPreferences? _settings;
  PersonalSyncStore? _transferOwner;
  SecurityController? _security;
  int? _coverSession;
  StreamSubscription<PersonalSyncState>? _subscription;
  Timer? _timer;
  bool _foreground = true, _hidden = true, _opened = false, _inFlight = false;
  int _epoch = 0;
  int _failures = 0;

  bool get _visible => mounted && !_hidden && _foreground;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final store = AppServicesScope.maybeOf(context)?.personalSync;
    final settings = ReadingScope.maybeOf(context);
    final security = SecurityScope.maybeOf(context);
    final hidden = personalSyncHidden(context);
    if (identical(_store, store) &&
        identical(_settings, settings) &&
        identical(_security, security) &&
        _coverSession == security?.coverSession &&
        _hidden == hidden) {
      return;
    }
    _security = security;
    _coverSession = security?.coverSession;
    _settings = settings;
    if (!identical(_store, store)) {
      _pause();
      unawaited(_subscription?.cancel());
      _store = store;
      _opened = false;
      _failures = 0;
      _status = null;
      _subscription = store?.changes.listen((state) {
        if (!mounted || !identical(_store, store)) return;
        final previous = _status;
        if (previous != null && state.revision < previous.revision) return;
        if (previous == null || !samePersonalSyncScope(previous, state)) {
          _pause();
        }
        _status = state;
        _opened = true;
        _failures = 0;
        _schedule();
      });
    }
    _hidden = hidden;
    _resume();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _resume();
  }

  void _pause() {
    _timer?.cancel();
    _epoch++;
    // A pending status read owns no transfer. A second pause, including
    // the resume following a store replacement, must not cancel a new job.
    final owner = _transferOwner;
    _transferOwner = null;
    if (owner != null) unawaited(owner.cancel());
  }

  void _resume() {
    _pause();
    if (!_visible || _store == null) return;
    _timer = Timer(const Duration(seconds: 4), _tick);
  }

  void _schedule({bool retry = false, PersonalSyncState? launch}) {
    _timer?.cancel();
    if (!_visible ||
        _status?.connected != true ||
        (_status?.content.changes != true && launch == null)) {
      return;
    }
    _timer = Timer(Duration(minutes: retry ? 5 : 1), () => _tick(launch));
  }

  Future<void> _tick([PersonalSyncState? launch]) async {
    final store = _store;
    final token = _epoch;
    bool current() =>
        _visible &&
        _epoch == token &&
        identical(store, _store) &&
        identical(_security, SecurityScope.maybeOf(context)) &&
        _security?.coverSession == _coverSession &&
        !personalSyncHidden(context);
    if (!current() || store == null) return;
    if (_inFlight) {
      _timer = Timer(const Duration(seconds: 10), () => _tick(launch));
      return;
    }
    _inFlight = true;
    var retry = false;
    var launchRetry = launch;
    try {
      final status = await store.load();
      if (!current()) return;
      final previous = _status;
      if (previous != null && status.revision < previous.revision) return;
      _status = status;
      // A retry belongs to this launch and its original consent. Never turn
      // it into a transfer for a replacement account or changed selection.
      if (launch != null &&
          (launch.revision != status.revision ||
              !samePersonalSyncScope(launch, status))) {
        return;
      }
      final atLaunch = (!_opened || launch != null) && status.content.launch;
      _opened = true;
      if (!status.connected ||
          (kIsWeb && status.provider == PersonalProvider.webDav)) {
        return;
      }
      if (!atLaunch && !status.content.changes) return;
      if (!atLaunch && !status.pending && !status.content.reader) return;
      if (atLaunch) launchRetry = status;
      _transferOwner = store;
      final after = await performPersonalSync(
        store,
        status,
        atLaunch ? SyncTrigger.launch : SyncTrigger.change,
        _settings,
        current,
        latestRevision: () => _status?.revision ?? status.revision,
      );
      _transferOwner = null;
      if (!current()) return;
      if (after.revision < (_status?.revision ?? -1)) return;
      _status = after;
      _failures = 0;
      if (after.revision != status.revision && after.applied > 0) {
        widget.onChanged();
      }
    } on PersonalFailure catch (failure) {
      // Only a transient, pre-write failure is eligible for a delayed retry.
      if (!mounted || !current()) return;
      retry =
          (failure.issue == PersonalIssue.network ||
              failure.issue == PersonalIssue.busy) &&
          _failures++ < 2;
      if (!retry) {
        if (_status?.content.automatic == true &&
            failure.issue != PersonalIssue.cancelled) {
          notify(context, context.l10n.personalAutomaticError);
        }
        _status = null;
      }
    } catch (_) {
      if (mounted && current()) {
        if (_status?.content.automatic == true) {
          notify(context, context.l10n.personalAutomaticError);
        }
        _status = null;
      }
    } finally {
      _transferOwner = null;
      _inFlight = false;
      if (current()) {
        _schedule(retry: retry, launch: retry ? launchRetry : null);
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pause();
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
