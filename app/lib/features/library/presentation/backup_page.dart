import 'package:omnira/design/motion.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../../../settings.dart' show ReadingPreferences;
import '../../../shared/domain/numbers.dart' show positiveInteger;
import '../domain/library.dart';
import '../../../l10n/app_strings.dart';
import '../../platform/platform_services.dart';
import '../../security/security_controller.dart';
import '../../storage/domain/destination.dart';
import '../../storage/storage_scope.dart';
import 'backup_preview.dart';
import 'custom_backup.dart';

part 'legacy_text_selection.dart';

class BackupPage extends StatelessWidget {
  const BackupPage({
    super.key,
    required this.library,
    required this.onChanged,
    this.embedded = false,
    this.header,
  });
  final BackupRepository library;
  final VoidCallback onChanged;
  final bool embedded;
  final Widget? header;

  // Keep the result with the review. Otherwise a later route can inherit
  // the message and cover its first actions after a quick return.
  @override
  Widget build(BuildContext context) => ScaffoldMessenger(
    child: _BackupView(library, onChanged, embedded: embedded, header: header),
  );
}

class _BackupView extends StatefulWidget {
  const _BackupView(
    this.library,
    this.onChanged, {
    required this.embedded,
    this.header,
  });
  final BackupRepository library;
  final VoidCallback onChanged;
  final bool embedded;
  final Widget? header;

  @override
  State<_BackupView> createState() => _BackupPageState();
}

/// The picker can temporarily cover the Android activity. Keep a pending
/// selection through that pause unless the vault actually locks. Any later
/// loss of the reviewed session requires a fresh, explicit decision.
final class _BackupSession {
  _BackupSession(this.page, this.security, this.reading) {
    security?.addListener(_check);
    reading?.addListener(_checkPrivacy);
  }

  final ModalRoute<dynamic> page;
  final SecurityController? security;
  final ReadingPreferences? reading;
  ModalRoute<dynamic>? _dialog;
  Completer<void>? _resume;
  bool _cancelled = false;
  bool reviewing = false;
  bool approved = false;
  RestoreProgress? progress;

  bool get active => !_cancelled && page.isCurrent && security?.sealed != true;

  // A single rebuild can coalesce entering and leaving incognito mode.
  // Once private, this session must never reuse the earlier approval.
  void _checkPrivacy() {
    if (reading?.incognito == true) cancel();
  }

  void _check() {
    final owner = security!;
    if (!owner.ready ||
        owner.session.locked ||
        (reviewing || approved) && owner.sealed) {
      cancel();
    } else if (!owner.sealed) {
      _resume?.complete();
      _resume = null;
    }
  }

  Future<void> waitForPicker() async {
    if (!_cancelled && security?.obscured == true) {
      await (_resume ??= Completer<void>()).future;
    }
  }

  void watch(ModalRoute<dynamic> route) {
    if (!route.isActive) return;
    _dialog = route;
    if (_cancelled || !route.isCurrent) cancel();
  }

  void cancel() {
    _cancelled = true;
    final stop = progress?.cancel;
    progress = null;
    if (stop != null) unawaited(stop());
    detach();
    _resume?.complete();
    _resume = null;
    final dialog = _dialog;
    _dialog = null;
    if (dialog == null) return;
    // Never pop a newer route or the lock screen above the retained navigator.
    scheduleMicrotask(() {
      if (dialog.isActive) dialog.navigator?.removeRoute(dialog);
    });
  }

  void detach() {
    security?.removeListener(_check);
    reading?.removeListener(_checkPrivacy);
  }
}

enum _BackupProblem {
  folder,
  save,
  unconfirmed,
  schedule,
  restoreSchedule,
  recoverSchedule,
  changed,
  limit,
  storage,
  restore,
  recover,
  recoverChanged,
  recoverLimit,
  illustratedUnsupported,
  noMatch;

  String message(AppStrings s, {required bool illustrated}) => switch (this) {
    _BackupProblem.folder => s.backupFolderFailed,
    _BackupProblem.save => s.backupSaveFailed,
    _BackupProblem.unconfirmed => s.backupWriteUnconfirmed,
    _BackupProblem.schedule ||
    _BackupProblem.restoreSchedule ||
    _BackupProblem.recoverSchedule => s.cloudScheduleError,
    _BackupProblem.changed => s.backupPreviewChanged,
    _BackupProblem.limit => s.backupPreviewLimit,
    _BackupProblem.storage => s.backupRestoreStorage,
    _BackupProblem.restore => s.backupRestoreFailed,
    _BackupProblem.recover =>
      illustrated ? s.backupIllustratedFailed : s.backupRecoverFailed,
    _BackupProblem.recoverChanged => s.backupRecoverChanged,
    _BackupProblem.recoverLimit => s.backupRecoverLimit,
    _BackupProblem.illustratedUnsupported => s.backupIllustratedUpgrade,
    _BackupProblem.noMatch =>
      illustrated ? s.backupIllustratedEmpty : s.backupRecoverEmpty,
  };
}

class _BackupPageState extends State<_BackupView> {
  final _scroll = ScrollController();
  _BackupSession? _pending;
  bool get busy => _pending != null;
  ({_BackupProblem issue, bool illustrated})? _problem;
  Set<BackupSection>? _retrySections;
  // Session-only results. No destination handles or approval tokens.
  ({
    Object key,
    BackupReport? restored,
    LegacyRecovery? recovered,
    bool illustrated,
    Set<BackupSection>? sections,
  })?
  _receipt;
  SecurityController? _security;
  ReadingPreferences? _reading;

  // The pending session detaches after the picker returns. A lock or private
  // interval can begin and end before the next inherited-scope rebuild.
  void _watchResult(ReadingPreferences? reading) {
    _reading = reading;
    _reading?.addListener(_forgetPrivateResult);
    _security?.addListener(_forgetPrivateResult);
  }

  void _forgetPrivateResult() {
    if (_reading?.incognito == true || _security?.sealed == true) {
      setState(_clearProblem);
    }
  }

  void _clearProblem() {
    _reading?.removeListener(_forgetPrivateResult);
    _security?.removeListener(_forgetPrivateResult);
    _problem = null;
    _receipt = null;
    _retrySections = null;
    _reading = null;
  }

  void _completed({
    BackupReport? restored,
    LegacyRecovery? recovered,
    bool illustrated = false,
    Set<BackupSection>? sections,
  }) {
    final reading = ReadingScope.maybeOf(context);
    if (reading?.incognito == true) return;
    setState(() {
      _receipt = (
        key: Object(),
        restored: restored,
        recovered: recovered,
        illustrated: illustrated,
        sections: sections,
      );
      _watchResult(reading);
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _failed(
    _BackupProblem problem, {
    Set<BackupSection>? sections,
    bool illustrated = false,
  }) {
    // The operation's finally block rebuilds the page. Store neither a file
    // path nor a preview token. A retry must always collect fresh approval.
    _clearProblem();
    _problem = (issue: problem, illustrated: illustrated);
    _retrySections = sections;
    if (sections != null) _watchResult(_pending?.reading);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  _BackupSession? _begin({
    bool reviewing = false,
    ReadingPreferences? reading,
    bool editingChoices = false,
  }) {
    final route = ModalRoute.of(context);
    final owner = SecurityScope.maybeOf(context);
    if (busy || route == null || !route.isCurrent || owner?.sealed == true) {
      return null;
    }
    final session = _BackupSession(route, owner, reading)
      ..reviewing = reviewing;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() {
      if (!editingChoices) _clearProblem();
      _pending = session;
    });
    return session;
  }

  void _finish(_BackupSession session) {
    session.detach();
    if (mounted) setState(() => _pending = null);
  }

  @override
  void didUpdateWidget(_BackupView old) {
    super.didUpdateWidget(old);
    if (!identical(old.library, widget.library)) {
      _pending?.cancel();
      _clearProblem();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final owner = SecurityScope.maybeOf(context);
    if (!identical(_security, owner) || owner?.sealed == true) {
      _clearProblem();
      _security = owner;
    }
    final pending = _pending;
    if (_receipt != null ||
        _retrySections != null ||
        pending?.reading != null) {
      final reading = ReadingScope.maybeOf(context);
      if (!identical(reading, pending?.reading ?? _reading) ||
          reading?.incognito == true) {
        _clearProblem();
        pending?.cancel();
      }
    }
    if (pending == null) return;
    if (!identical(ModalRoute.of(context), pending.page) ||
        !identical(owner, pending.security) ||
        !pending.reviewing && !pending.page.isCurrent) {
      pending.cancel();
    }
  }

  @override
  void dispose() {
    _pending?.cancel();
    _clearProblem();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _restore({
    LegacyTextRecovery? text,
    IllustratedChapterRecovery? illustrated,
    BackupReport? afterRestore,
  }) async {
    final recovery = illustrated ?? text;
    if (recovery != null && !identical(recovery, widget.library)) return;
    if (afterRestore != null &&
        (recovery == null || _receipt?.restored != afterRestore)) {
      return;
    }
    final reading =
        afterRestore != null || recovery is SelectedLegacyTextRecovery
        ? ReadingScope.maybeOf(context)
        : null;
    final review = _begin(reading: reading);
    if (review == null) return;
    final library = widget.library;
    final onChanged = widget.onChanged;
    final recovering = recovery != null;
    var empty = false;
    var offered = false;
    var prompted = false;
    BackupReport? report;
    LegacyRecovery? result;

    bool private() =>
        reading?.incognito == true ||
        review.security?.session.adultLocked == true;
    void guardReceipt() {
      if (private()) review.cancel();
    }

    final labels = context.l10n;
    var restoreReported = false;
    OperationControls? controls;
    void progress(RestoreProgress value) {
      if (!mounted || review._cancelled || !identical(review, _pending)) return;
      setState(() => review.progress = value);
      if (!restoreReported || !review.approved) return;
      final cancel = value.cancel;
      if (cancel != null) {
        controls ??= OperationControls(
          cancel: (label: labels.cancel, run: cancel),
        );
      }
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'restore',
            kind: OperationKind.restore,
            status: OperationStatus.running,
            channel: labels.backupAndRestore,
            title: labels.restoreBackup,
            completed: value.percent,
            total: value.percent == null ? null : 100,
            controls: cancel == null ? null : controls,
          ),
        ),
      );
    }

    Future<bool> decide(Future<bool> Function() prompt) async {
      // Dismissing a preview ends the decision for this picker invocation.
      // A repeated callback must not re-open it or approve another plan.
      if (prompted) return false;
      prompted = true;
      await review.waitForPicker();
      if (!mounted ||
          !review.active ||
          review.reviewing ||
          review.approved ||
          !identical(review, _pending) ||
          !identical(library, widget.library)) {
        return false;
      }
      setState(() => review.reviewing = true);
      try {
        final accepted = await prompt();
        review.approved =
            accepted &&
            mounted &&
            review.active &&
            identical(review, _pending) &&
            identical(library, widget.library) &&
            identical(review.security, SecurityScope.maybeOf(context));
        if (review.approved) {
          restoreReported = true;
          unawaited(
            operationNotifications.report(
              OperationNotice(
                id: 'restore',
                kind: OperationKind.restore,
                status: OperationStatus.running,
                channel: labels.backupAndRestore,
                title: labels.restoreBackup,
              ),
            ),
          );
        }
        return review.approved;
      } finally {
        if (mounted) setState(() => review.reviewing = false);
      }
    }

    try {
      if ((afterRestore != null || illustrated != null) && private()) {
        notify(context, context.l10n.libraryCareArchivePrivate);
        return;
      }
      if (afterRestore != null) {
        review.security?.addListener(guardReceipt);
      }
      if (recovery == null) {
        Future<bool> approve(BackupReport plan) => decide(
          () => showBackupPreview(context, plan, onRoute: review.watch),
        );
        report = library is CancellableBackupRestore
            ? await library.restoreWithProgress(approve, progress)
            : await library.restore(approve);
      } else {
        // One archive can offer one decision. Cancellation or failure after
        // opening the selector must never turn into approval for every book.
        bool offer(LegacyRecovery preview) {
          if (offered) return false;
          offered = true;
          if (preview.chapters == 0 || preview.books == 0) {
            empty = true;
            return false;
          }
          return true;
        }

        Future<bool> approveLegacy(LegacyRecovery preview) async {
          if (!offer(preview)) return false;
          return decide(() {
            final strings = context.l10n;
            return confirmReaderAction(
              context,
              strings.backupRecoverTitle,
              [
                strings.libraryCareArchiveAll,
                strings.backupRecoverDetail(preview.chapters, preview.books),
              ].join('\n\n'),
              action: strings.backupRecoverConfirm,
              onRoute: review.watch,
            );
          });
        }

        Future<List<int>?> select(
          LegacyRecovery plan,
          List<LegacyRecoveryBook> choices,
        ) async {
          if (!offer(plan)) return null;
          List<int>? slots;
          final accepted = await decide(() async {
            if (!mounted ||
                !identical(reading, ReadingScope.maybeOf(context))) {
              return false;
            }
            final security = review.security;
            if (reading?.incognito == true ||
                security?.session.adultLocked == true) {
              notify(context, context.l10n.libraryCareArchivePrivate);
              return false;
            }
            if (choices.length > 10000) throw RestoreIssue.limit;
            final available = <int>{};
            var chapters = 0;
            for (final book in choices) {
              if (book.chapters <= 0 ||
                  book.slot < 0 ||
                  book.slot >= 10000 ||
                  !available.add(book.slot)) {
                throw RestoreIssue.stale;
              }
              chapters += book.chapters;
            }
            if (choices.length != plan.books || chapters != plan.chapters) {
              throw RestoreIssue.stale;
            }
            // The picker may have obscured the app. Bind the private book
            // list to the resumed session, never to the pre-picker session.
            final session = security?.coverSession;
            void privacyChanged() {
              if (reading?.incognito == true ||
                  security?.session.adultLocked == true ||
                  security?.coverSession != session) {
                review.cancel();
              }
            }

            security?.addListener(privacyChanged);
            reading?.addListener(privacyChanged);
            final lifecycle = AppLifecycleListener(
              onHide: review.cancel,
              onPause: review.cancel,
            );
            try {
              final selected = await _selectRecoveryBooks(
                context,
                plan,
                List<LegacyRecoveryBook>.unmodifiable(choices),
                review.watch,
                illustrated: illustrated != null,
              );
              if (selected == null ||
                  selected.isEmpty ||
                  !mounted ||
                  reading?.incognito == true ||
                  security?.session.adultLocked == true ||
                  security?.coverSession != session ||
                  !review.active ||
                  !identical(reading, ReadingScope.maybeOf(context))) {
                return false;
              }
              for (final slot in selected) {
                if (!available.remove(slot)) throw RestoreIssue.stale;
              }
              slots = List<int>.unmodifiable(selected);
              return true;
            } finally {
              lifecycle.dispose();
              security?.removeListener(privacyChanged);
              reading?.removeListener(privacyChanged);
            }
          });
          return accepted ? slots : null;
        }

        if (illustrated != null) {
          // Only the reviewed slots may be restored, even on older hosts.
          result = await illustrated.recoverIllustratedChapters(select: select);
        } else if (recovery is SelectedLegacyTextRecovery) {
          result = await recovery.recoverSelectedText(
            select: select,
            approveLegacy: approveLegacy,
          );
        } else {
          result = await recovery.recoverLegacyText(approveLegacy);
        }
      }
      if (afterRestore != null &&
          !empty &&
          !review.approved &&
          result == null) {
        // Cancelling the picker or the selection returns to the receipt.
        // Another attempt must collect a fresh file, plan and approval.
        await review.waitForPicker();
        if (mounted &&
            identical(_pending, review) &&
            review.active &&
            !private() &&
            identical(library, widget.library) &&
            identical(reading, ReadingScope.maybeOf(context)) &&
            identical(review.security, SecurityScope.maybeOf(context))) {
          _completed(restored: afterRestore);
        }
      } else if (empty || result?.chapters == 0) {
        await review.waitForPicker();
        if (mounted && review.active) {
          _failed(_BackupProblem.noMatch, illustrated: illustrated != null);
        }
      }
      final done =
          review.approved &&
          (report != null ||
              (result != null && result.chapters > 0 && result.books > 0));
      if (restoreReported && done) {
        restoreReported = false;
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'restore',
              kind: OperationKind.restore,
              status: OperationStatus.completed,
              channel: labels.backupAndRestore,
              title: labels.backupRestoredSuccessfully,
            ),
          ),
        );
      }
    } catch (error) {
      if (restoreReported) {
        restoreReported = false;
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'restore',
              kind: OperationKind.restore,
              status: OperationStatus.failed,
              channel: labels.backupAndRestore,
              title: labels.backupRestoreFailed,
            ),
          ),
        );
      }
      await review.waitForPicker();
      if (!mounted || !review.active) return;
      final problem = switch (error) {
        BackupWriteUnconfirmed() => _BackupProblem.unconfirmed,
        // Android blocked the merge before it began. Retry opens the same
        // picker with a fresh decision, never the previous file or slots.
        BackupScheduleUnconfirmed() =>
          recovering
              ? _BackupProblem.recoverSchedule
              : _BackupProblem.restoreSchedule,
        RestoreIssue.illustratedUnsupported =>
          _BackupProblem.illustratedUnsupported,
        RestoreIssue.storage =>
          recovering ? _BackupProblem.recover : _BackupProblem.storage,
        RestoreIssue.stale =>
          recovering ? _BackupProblem.recoverChanged : _BackupProblem.changed,
        RestoreIssue.limit =>
          recovering ? _BackupProblem.recoverLimit : _BackupProblem.limit,
        _ => recovering ? _BackupProblem.recover : _BackupProblem.restore,
      };
      _failed(problem, illustrated: illustrated != null);
      return;
    } finally {
      if (afterRestore != null) {
        review.security?.removeListener(guardReceipt);
      }
      if (restoreReported) {
        restoreReported = false;
        unawaited(operationNotifications.clear('restore'));
      }
      _finish(review);
    }

    final recovered = result != null && result.chapters > 0 && result.books > 0;
    if (review.approved && (report != null || recovered)) {
      // The write belongs to the original library even after Back.
      onChanged();
      if (!mounted || !review.active) return;
      if (illustrated != null &&
          (reading?.incognito == true ||
              review.security?.session.adultLocked == true ||
              !identical(reading, ReadingScope.maybeOf(context)))) {
        return;
      }
      if (ReadingScope.maybeOf(context)?.incognito == true) {
        notify(context, context.l10n.backupRestoredSuccessfully);
      } else {
        _completed(
          restored: report,
          recovered: result,
          illustrated: illustrated != null,
        );
      }
    }
  }

  Future<void> _folder(BackupDestination storage) async {
    if (!identical(StorageScope.of(context), storage)) return;
    final session = _begin(reviewing: true);
    if (session == null) return;
    bool active() =>
        mounted &&
        session.active &&
        identical(StorageScope.of(context), storage);
    try {
      final choose = await showModalBottomSheet<bool>(
        context: context,
        useSafeArea: true,
        builder: (context) {
          final route = ModalRoute.of(context)!;
          session.watch(route);
          final strings = context.l10n;
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ActionTile(
                  icon: Icons.folder_open_outlined,
                  title: strings.selectFolder,
                  onTap: () {
                    if (route.isCurrent) Navigator.pop(context, true);
                  },
                ),
                ActionTile(
                  icon: Icons.lock_outline,
                  title: strings.useAppStorage,
                  onTap: () {
                    if (route.isCurrent) Navigator.pop(context, false);
                  },
                ),
              ],
            ),
          );
        },
      );
      if (!active() || choose == null) return;
      setState(() => session.reviewing = false);
      if (choose) {
        await storage.chooseFolder();
      } else {
        await storage.useAppStorage();
      }
    } catch (_) {
      await session.waitForPicker();
      if (active()) _failed(_BackupProblem.folder);
    } finally {
      _finish(session);
    }
  }

  Future<void> _customBackup(
    CustomBackupRepository archive, {
    Set<BackupSection>? initial,
  }) async {
    if (busy || !identical(widget.library, archive)) return;
    final reading = ReadingScope.maybeOf(context);
    final draft = initial ?? _retrySections ?? const <BackupSection>{};
    // Cancelling a second review must discard its edits without losing the
    // last reviewed choices. No earlier approval or destination is reused.
    final session = _begin(
      reviewing: true,
      reading: reading,
      editingChoices: initial != null || _retrySections != null,
    );
    if (session == null) return;
    bool active() =>
        mounted &&
        session.active &&
        identical(widget.library, archive) &&
        identical(SecurityScope.maybeOf(context), session.security) &&
        identical(ReadingScope.maybeOf(context), reading) &&
        reading?.incognito != true;

    Set<BackupSection>? selection;
    final labels = context.l10n;
    try {
      if (reading?.incognito == true) {
        notify(context, labels.backupPrivate);
        return;
      }
      selection = await chooseBackupSections(
        context,
        initial: draft,
        onRoute: session.watch,
      );
      if (selection == null || !active()) return;
      setState(() {
        _clearProblem();
        session.reviewing = false;
        session.approved = true;
      });
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'backup',
            kind: OperationKind.backup,
            status: OperationStatus.running,
            channel: labels.backupAndRestore,
            title: labels.createBackup,
          ),
        ),
      );
      final saved = await archive.backupCustom(selection, active);
      if (!active()) {
        unawaited(operationNotifications.clear('backup'));
        return;
      }
      if (saved) {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'backup',
              kind: OperationKind.backup,
              status: OperationStatus.completed,
              channel: labels.backupAndRestore,
              title: labels.backupSaved,
            ),
          ),
        );
        _completed(sections: selection);
      } else {
        unawaited(operationNotifications.clear('backup'));
        // A dismissed destination picker keeps only the choices. Reopening
        // Customize still requires fresh approval and a new destination.
        _retrySections = selection;
        _watchResult(reading);
      }
    } catch (error) {
      if (!active()) {
        unawaited(operationNotifications.clear('backup'));
        return;
      }
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'backup',
            kind: OperationKind.backup,
            status: OperationStatus.failed,
            channel: labels.backupAndRestore,
            title: labels.backupSaveFailed,
          ),
        ),
      );
      if (error is BackupWriteUnconfirmed) {
        _failed(_BackupProblem.unconfirmed);
      } else {
        _failed(_BackupProblem.save, sections: selection ?? draft);
      }
    } finally {
      _finish(session);
    }
  }

  Future<void> _save({bool saveAs = false}) async {
    final reading = ReadingScope.maybeOf(context);
    if (reading?.incognito == true) {
      notify(context, context.l10n.backupPrivate);
      return;
    }
    final session = _begin(reading: reading);
    if (session == null) return;
    final storage = StorageScope.of(context);
    final archive = widget.library;
    bool active() =>
        mounted &&
        session.active &&
        identical(widget.library, archive) &&
        identical(StorageScope.of(context), storage) &&
        identical(SecurityScope.maybeOf(context), session.security) &&
        identical(ReadingScope.maybeOf(context), reading) &&
        reading?.incognito != true;
    final labels = context.l10n;
    unawaited(
      operationNotifications.report(
        OperationNotice(
          id: 'backup',
          kind: OperationKind.backup,
          status: OperationStatus.running,
          channel: labels.backupAndRestore,
          title: labels.createBackup,
        ),
      ),
    );
    try {
      bool saved;
      if (!saveAs &&
          storage != null &&
          storage.label != null &&
          archive is BackupArchive) {
        await storage.write(archive as BackupArchive, stillApproved: active);
        saved = true;
      } else {
        saved = await archive.backup(stillApproved: active);
      }
      await session.waitForPicker();
      if (saved && active()) {
        unawaited(
          operationNotifications.report(
            OperationNotice(
              id: 'backup',
              kind: OperationKind.backup,
              status: OperationStatus.completed,
              channel: labels.backupAndRestore,
              title: labels.backupSaved,
            ),
          ),
        );
        _completed();
      } else {
        unawaited(operationNotifications.clear('backup'));
      }
    } catch (error) {
      await session.waitForPicker();
      if (!active()) {
        unawaited(operationNotifications.clear('backup'));
        return;
      }
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'backup',
            kind: OperationKind.backup,
            status: OperationStatus.failed,
            channel: labels.backupAndRestore,
            title: labels.backupSaveFailed,
          ),
        ),
      );
      _failed(switch (error) {
        BackupWriteUnconfirmed() => _BackupProblem.unconfirmed,
        BackupScheduleUnconfirmed() => _BackupProblem.schedule,
        _ => _BackupProblem.save,
      });
    } finally {
      _finish(session);
    }
  }

  Widget _result(AppStrings s, List<Widget> recoveryActions) {
    final receipt = _receipt!;
    bool current() => mounted && !busy && identical(_receipt?.key, receipt.key);
    final restored = receipt.restored;
    final recovered = receipt.recovered;
    final sections = receipt.sections;
    final library = widget.library;
    final message = restored != null
        ? backupRestoreMessage(context, restored)
        : recovered != null && receipt.illustrated
        ? s.backupIllustratedDone(recovered.chapters, recovered.books)
        : recovered != null
        ? s.backupRecoverDone(recovered.chapters, recovered.books)
        : s.backupSaved;
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                message,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (restored != null && restored.unavailable > 0) ...[
              const SizedBox(height: Space.sm),
              Text(s.backupUnavailable(restored.unavailable)),
            ],
            if (restored != null && recoveryActions.isNotEmpty) ...[
              const SizedBox(height: Space.md),
              Text(
                restored.unavailable > 0
                    ? s.libraryCareRestoreMissing
                    : s.libraryCareRestoreDuplicates,
              ),
              ...recoveryActions,
            ],
            if (sections != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                s.libraryCareOptional(
                  s.formatNumber(sections.length),
                  s.formatNumber(BackupSection.values.length),
                ),
              ),
              if (sections.isNotEmpty)
                Text(
                  [
                    for (final section in BackupSection.values)
                      if (sections.contains(section))
                        backupSectionLabel(s, section),
                  ].join(' · '),
                ),
            ],
            Wrap(
              alignment: WrapAlignment.end,
              spacing: Space.sm,
              children: [
                TextButton(
                  onPressed: () {
                    if (current()) setState(_clearProblem);
                  },
                  child: Text(s.close),
                ),
                if (sections != null)
                  if (library case final CustomBackupRepository custom)
                    FilledButton.tonal(
                      onPressed: () {
                        if (current()) _customBackup(custom, initial: sections);
                      },
                      child: Text(s.bookFlowReuseSections),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _feedback(
    AppStrings strings,
    _BackupProblem problem, {
    required bool illustrated,
  }) {
    final state = (problem, widget.library, _retrySections);
    final VoidCallback? retry = switch (state) {
      (_, final CustomBackupRepository library, Set<BackupSection>()) =>
        () => _customBackup(library),
      (_BackupProblem.save, _, null) => () => _save(saveAs: true),
      (
        _BackupProblem.changed ||
            _BackupProblem.limit ||
            _BackupProblem.storage ||
            _BackupProblem.restoreSchedule ||
            _BackupProblem.restore,
        _,
        _,
      ) =>
        _restore,
      (
        _BackupProblem.recover ||
            _BackupProblem.recoverSchedule ||
            _BackupProblem.recoverLimit ||
            _BackupProblem.noMatch ||
            _BackupProblem.recoverChanged,
        final LegacyTextRecovery library,
        _,
      ) =>
        illustrated
            ? library is IllustratedChapterRecovery
                  ? () => _restore(illustrated: library)
                  : null
            : () => _restore(text: library),
      _ => null,
    };
    return Semantics(
      liveRegion: true,
      child: Card.outlined(
        child: Padding(
          padding: const EdgeInsets.all(Space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (illustrated) ...[
                Text(
                  strings.backupIllustrated,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: Space.sm),
              ],
              Text(problem.message(strings, illustrated: illustrated)),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: Space.sm,
                children: [
                  TextButton(
                    onPressed: () => setState(_clearProblem),
                    child: Text(strings.close),
                  ),
                  if (retry != null)
                    FilledButton.tonal(
                      onPressed: retry,
                      child: Text(
                        problem == _BackupProblem.save && _retrySections == null
                            ? strings.backupSaveAs
                            : strings.retry,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final storage = StorageScope.of(context);
    final folders =
        storage != null &&
        storage.canChooseFolder &&
        widget.library is BackupArchive;
    final restored = _receipt?.restored;
    final receiptKey = _receipt?.key;
    bool currentReceipt() => mounted && identical(receiptKey, _receipt?.key);
    final receiptActions = <Widget>[];
    final recoveryActions = <Widget>[];
    final unlocked = _security?.session.adultLocked != true;
    final missing = restored != null && restored.unavailable > 0 && unlocked;
    if (widget.library case final LegacyTextRecovery library) {
      // Skipped books aren't counted as newly unavailable chapters. Only
      // a fresh recovery preview can establish whether any text matches.
      final suggest =
          missing || (unlocked && restored != null && restored.duplicates > 0);
      (suggest ? receiptActions : recoveryActions).add(
        ActionTile(
          icon: Icons.text_snippet_outlined,
          title: strings.backupRecoverText,
          subtitle: strings.backupRecoverHint,
          onTap: busy
              ? null
              : () {
                  if (currentReceipt()) {
                    _restore(
                      text: library,
                      afterRestore: suggest ? restored : null,
                    );
                  }
                },
        ),
      );
    }
    if (widget.library case final IllustratedChapterRecovery library) {
      (missing ? receiptActions : recoveryActions).add(
        ActionTile(
          icon: Icons.collections_outlined,
          title: strings.backupIllustrated,
          subtitle: strings.backupIllustratedHint,
          onTap: busy
              ? null
              : () {
                  if (currentReceipt()) {
                    _restore(
                      illustrated: library,
                      afterRestore: missing ? restored : null,
                    );
                  }
                },
        ),
      );
    }
    return Scaffold(
      appBar: widget.embedded
          ? null
          : AppBar(title: Text(strings.backupAndRestore)),
      body: SafeArea(
        top: !widget.embedded,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Stack(
              children: [
                ListView(
                  controller: _scroll,
                  padding: Space.sheet,
                  children: [
                    if (_receipt != null) _result(strings, receiptActions),
                    if (_problem case final problem?)
                      _feedback(
                        strings,
                        problem.issue,
                        illustrated: problem.illustrated,
                      ),
                    if (folders)
                      ActionTile(
                        icon: Icons.folder_outlined,
                        title: strings.backupFolder,
                        subtitle: storage.label ?? strings.backupAskFolder,
                        onTap: busy ? null : () => _folder(storage),
                      ),
                    ActionTile(
                      icon: Icons.backup_outlined,
                      title: strings.createBackup,
                      subtitle: strings.backupContents,
                      onTap: busy ? null : _save,
                    ),
                    if (widget.library is BackupArchive)
                      Padding(
                        padding: Space.gutter,
                        child: Text(
                          strings.mediaBackupIncluded,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    if (widget.library case final CustomBackupRepository custom)
                      ActionTile(
                        icon: Icons.tune_rounded,
                        title: strings.backupCustomize,
                        subtitle: strings.backupCustomizeHint,
                        onTap: busy ? null : () => _customBackup(custom),
                      ),
                    if (folders && storage.label != null)
                      ActionTile(
                        icon: Icons.save_as_outlined,
                        title: strings.backupSaveAs,
                        onTap: busy ? null : () => _save(saveAs: true),
                      ),
                    ActionTile(
                      icon: Icons.restore_rounded,
                      title: strings.restoreBackup,
                      subtitle: strings.backupSelect,
                      onTap: busy ? null : _restore,
                    ),
                    ...recoveryActions,
                    if (widget.header case final extra?) ...[
                      const SizedBox(height: Space.lg),
                      extra,
                    ],
                    const SizedBox(height: Space.lg),
                    SectionHeader(
                      strings.backupImportApps,
                      icon: Icons.download_rounded,
                    ),
                    SettingsGroup(
                      children: [
                        ActionTile(
                          icon: Icons.import_export_rounded,
                          title: strings.backupImportIReader,
                          subtitle: strings.backupImportIReaderHint,
                          onTap: busy ? null : _restore,
                        ),
                        ActionTile(
                          icon: Icons.file_download_outlined,
                          title: strings.backupImportLnReader,
                          subtitle: strings.backupImportLnReaderHint,
                          onTap: busy ? null : _restore,
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.lg),
                    SectionHeader(
                      strings.backupFoldersFormats,
                      icon: Icons.folder_special_outlined,
                    ),
                    SettingsGroup(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.inventory_2_outlined),
                          title: Text(strings.backupLibraryStorage),
                          subtitle: Text(strings.backupDatabase),
                        ),
                        if (!folders)
                          ListTile(
                            leading: const Icon(Icons.folder_outlined),
                            title: Text(strings.backupDestination),
                            subtitle: Text(
                              storage?.label ?? strings.backupFallback,
                            ),
                          ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(
                            Space.lg,
                            Space.xs,
                            Space.lg,
                            Space.md,
                          ),
                          child: Wrap(
                            spacing: Space.xs,
                            runSpacing: Space.xs,
                            children: [
                              Chip(label: Text(strings.backupEpub)),
                              Chip(label: Text(strings.appHomeComicImport)),
                              Chip(label: Text(strings.backupMarkdown)),
                              Chip(label: Text(strings.backupPdf)),
                              Chip(label: Text(strings.backupNrb)),
                              Chip(label: Text(strings.backupLegacy)),
                              Chip(label: Text(strings.backupLnReader)),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: Space.md),
                    Padding(
                      padding: const EdgeInsets.all(Space.lg),
                      child: Text(
                        strings.backupPrivacy,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
                if (_pending case final session?
                    when !session.reviewing && session.progress != null)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: _RestoreProgressBar(
                      session.progress!,
                      applying: session.approved,
                    ),
                  )
                else if (busy && _pending?.reviewing != true)
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: LoadingBar(),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RestoreProgressBar extends StatelessWidget {
  const _RestoreProgressBar(this.progress, {required this.applying});
  final RestoreProgress progress;
  final bool applying;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final label = applying ? s.backupApplying : s.backupChecking;
    final n = progress.percent;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      elevation: 2,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: Space.gutter,
            child: Row(
              children: [
                Expanded(child: Text(label)),
                if (n != null) Text(s.readerProgressPercent(n)),
                if (progress.cancel case final cancel?)
                  TextButton(onPressed: cancel, child: Text(s.cancel)),
              ],
            ),
          ),
          LinearProgressIndicator(
            value: n == null ? null : n / 100,
            semanticsLabel: label,
          ),
        ],
      ),
    );
  }
}
