import 'package:nextreader/design/motion.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../design/controls.dart';
import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/navigation.dart';
import '../../../design/theme.dart';
import '../domain/library.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart';
import '../../storage/domain/destination.dart';
import '../../storage/storage_scope.dart';
import 'backup_preview.dart';
import 'custom_backup.dart';

class BackupPage extends StatelessWidget {
  const BackupPage({super.key, required this.library, required this.onChanged});
  final BackupRepository library;
  final VoidCallback onChanged;

  // Keep the result with the review. Otherwise a later route can inherit
  // the message and cover its first actions after a quick return.
  @override
  Widget build(BuildContext context) =>
      ScaffoldMessenger(child: _BackupView(library, onChanged));
}

class _BackupView extends StatefulWidget {
  const _BackupView(this.library, this.onChanged);
  final BackupRepository library;
  final VoidCallback onChanged;

  @override
  State<_BackupView> createState() => _BackupPageState();
}

/// The picker can temporarily cover the Android activity. Keep a pending
/// selection through that pause unless the vault actually locks. Any later
/// loss of the reviewed session requires a fresh, explicit decision.
final class _RestoreReview {
  _RestoreReview(this.page, this.security) {
    security?.addListener(_check);
  }

  final ModalRoute<dynamic> page;
  final SecurityController? security;
  ModalRoute<dynamic>? _dialog;
  Completer<void>? _resume;
  bool _cancelled = false;
  bool reviewing = false;
  bool approved = false;

  bool get active => !_cancelled && page.isCurrent && security?.sealed != true;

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

  void detach() => security?.removeListener(_check);
}

class _BackupPageState extends State<_BackupView> {
  bool busy = false;
  _RestoreReview? _pending;

  @override
  void didUpdateWidget(_BackupView old) {
    super.didUpdateWidget(old);
    if (!identical(old.library, widget.library)) _pending?.cancel();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pending = _pending;
    if (pending == null) return;
    if (!identical(ModalRoute.of(context), pending.page) ||
        !identical(SecurityScope.maybeOf(context), pending.security) ||
        !pending.reviewing && !pending.page.isCurrent) {
      pending.cancel();
    }
  }

  @override
  void dispose() {
    _pending?.cancel();
    super.dispose();
  }

  Future<void> _restore({LegacyTextRecovery? recovery}) async {
    final route = ModalRoute.of(context);
    final owner = SecurityScope.maybeOf(context);
    if (busy ||
        route == null ||
        !route.isCurrent ||
        owner?.sealed == true ||
        recovery != null && !identical(recovery, widget.library)) {
      return;
    }
    final review = _RestoreReview(route, owner);
    final library = widget.library;
    final onChanged = widget.onChanged;
    final legacy = recovery != null;
    var empty = false;
    BackupReport? report;
    LegacyRecovery? result;

    Future<bool> decide(Future<bool> Function() prompt) async {
      await review.waitForPicker();
      if (!mounted || !review.active) return false;
      setState(() => review.reviewing = true);
      try {
        final accepted = await prompt();
        review.approved = accepted && mounted && review.active;
        return review.approved;
      } finally {
        if (mounted) setState(() => review.reviewing = false);
      }
    }

    setState(() {
      busy = true;
      _pending = review;
    });
    try {
      if (recovery == null) {
        report = await library.restore(
          (plan) => decide(
            () => showBackupPreview(context, plan, onRoute: review.watch),
          ),
        );
      } else {
        result = await recovery.recoverLegacyText((preview) async {
          if (preview.chapters == 0 || preview.books == 0) {
            empty = true;
            return false;
          }
          return decide(() {
            final strings = context.l10n;
            return confirmReaderAction(
              context,
              strings.backupRecoverTitle,
              strings.backupRecoverDetail(preview.chapters, preview.books),
              action: strings.backupRecoverConfirm,
              onRoute: review.watch,
            );
          });
        });
      }
    } catch (error) {
      if (!mounted || !review.active) return;
      final strings = context.l10n;
      notify(context, switch (error) {
        BackupWriteUnconfirmed() => strings.backupWriteUnconfirmed,
        BackupScheduleUnconfirmed() => strings.cloudScheduleError,
        RestoreIssue.stale =>
          legacy ? strings.backupRecoverChanged : strings.backupPreviewChanged,
        RestoreIssue.limit =>
          legacy ? strings.backupRecoverLimit : strings.backupPreviewLimit,
        _ => legacy ? strings.backupRecoverFailed : strings.backupRestoreFailed,
      });
      return;
    } finally {
      review.detach();
      _pending = null;
      if (mounted) setState(() => busy = false);
    }

    final recovered = result != null && result.chapters > 0 && result.books > 0;
    if (review.approved && (report != null || recovered)) {
      // The write belongs to the original library even after Back.
      onChanged();
      if (!mounted || !review.active) return;
      notify(
        context,
        report != null
            ? backupRestoreMessage(context, report)
            : context.l10n.backupRecoverDone(result!.chapters, result.books),
      );
    } else if (mounted && review.active && (empty || result?.chapters == 0)) {
      notify(context, context.l10n.backupRecoverEmpty);
    }
  }

  Future<void> _folder(BackupDestination storage) async {
    if (busy) return;
    final strings = context.l10n;
    final choose = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      builder: (context) => SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ActionTile(
              icon: Icons.folder_open_outlined,
              title: strings.selectFolder,
              onTap: () => Navigator.pop(context, true),
            ),
            ActionTile(
              icon: Icons.lock_outline,
              title: strings.useAppStorage,
              onTap: () => Navigator.pop(context, false),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choose == null) return;
    setState(() => busy = true);
    try {
      if (choose) {
        await storage.chooseFolder();
      } else {
        await storage.useAppStorage();
      }
    } catch (_) {
      if (mounted) {
        notify(context, context.l10n.backupFolderFailed);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _customBackup(CustomBackupRepository archive) async {
    final owner = SecurityScope.maybeOf(context);
    final reading = ReadingScope.maybeOf(context);
    final route = ModalRoute.of(context);
    if (busy || route == null || !route.isCurrent || owner?.sealed == true) {
      return;
    }
    if (reading?.incognito == true) {
      notify(context, context.l10n.backupPrivate);
      return;
    }
    var revoked = false;
    void watch() {
      if (owner?.sealed == true || reading?.incognito == true) revoked = true;
    }

    bool active() =>
        mounted &&
        !revoked &&
        route.isCurrent &&
        identical(widget.library, archive) &&
        identical(SecurityScope.maybeOf(context), owner) &&
        identical(ReadingScope.maybeOf(context), reading);
    owner?.addListener(watch);
    reading?.addListener(watch);
    setState(() => busy = true);
    try {
      final selection = await chooseBackupSections(context);
      if (selection == null || !active()) return;
      final saved = await archive.backupCustom(selection, active);
      if (mounted && saved && active()) {
        notify(context, context.l10n.backupSaved);
      }
    } catch (error) {
      if (mounted && active()) {
        notify(
          context,
          error is BackupWriteUnconfirmed
              ? context.l10n.backupWriteUnconfirmed
              : context.l10n.backupSaveFailed,
        );
      }
    } finally {
      owner?.removeListener(watch);
      reading?.removeListener(watch);
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _save({bool saveAs = false}) async {
    if (busy) return;
    final storage = StorageScope.of(context);
    final archive = widget.library;
    setState(() => busy = true);
    try {
      bool saved;
      if (!saveAs &&
          storage != null &&
          storage.label != null &&
          archive is BackupArchive) {
        await storage.write(archive as BackupArchive);
        saved = true;
      } else {
        saved = await archive.backup();
      }
      if (saved && mounted) notify(context, context.l10n.backupSaved);
    } catch (error) {
      if (mounted) {
        final strings = context.l10n;
        notify(context, switch (error) {
          BackupWriteUnconfirmed() => strings.backupWriteUnconfirmed,
          BackupScheduleUnconfirmed() => strings.cloudScheduleError,
          RestoreIssue.stale => strings.backupPreviewChanged,
          RestoreIssue.limit => strings.backupPreviewLimit,
          _ => strings.backupSaveFailed,
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.l10n;
    final storage = StorageScope.of(context);
    final folders =
        storage != null &&
        storage.canChooseFolder &&
        widget.library is BackupArchive;
    return Scaffold(
      appBar: AppBar(title: Text(strings.backupAndRestore)),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: SingleChildScrollView(
              padding: Space.sheet,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (busy && _pending?.reviewing != true) const LoadingBar(),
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
                  if (widget.library case final LegacyTextRecovery library)
                    ActionTile(
                      icon: Icons.text_snippet_outlined,
                      title: strings.backupRecoverText,
                      subtitle: strings.backupRecoverHint,
                      onTap: busy ? null : () => _restore(recovery: library),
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
                            Chip(label: Text(strings.backupMarkdown)),
                            Chip(label: Text(strings.backupPdf)),
                            Chip(label: Text(strings.backupNrb)),
                            Chip(label: Text(strings.backupLegacy)),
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
            ),
          ),
        ),
      ),
    );
  }
}
