import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../../settings.dart';
import '../../platform/domain/operation_progress.dart';
import '../../platform/platform_services.dart' show operationNotifications;
import '../../security/security_controller.dart';
import '../device_translation.dart';
import '../domain/reading_rules.dart';
import '../domain/shared_translation.dart';
import '../domain/translation_keys.dart';
import '../domain/translation_service.dart';
import '../domain/translation_settings.dart';
import 'editors.dart';
import 'reader_translation_controls.dart';
import 'shared_settings.dart' show sharingError;
import 'translation_credentials.dart';
import 'translation_messages.dart';
import 'translation_notifications.dart';

part 'approved_publication.dart';
part 'following_chapter.dart';

typedef TranslationReceipt = ({String? text, int queued});

/// One approval surface for the reader, playback, and background chapters.
/// Returning a receipt keeps the one-request key inside its input field.
class TranslationSheet extends StatefulWidget {
  const TranslationSheet({
    super.key,
    required this.repository,
    required this.service,
    required this.bookId,
    required this.chapterIndices,
    this.title,
    this.onSaved,
    this.onPreview,
    this.publication,
    this.reading,
    this.text,
    this.retry,
  });

  final TranslationRepository repository;
  final TranslationService service;
  final int bookId;
  final List<int> chapterIndices;
  final String? title;
  final ValueChanged<bool>? onSaved;
  final VoidCallback? onPreview;
  final SharedTranslations? publication;
  final ReadingPreferences? reading;
  final String? text;
  final TranslationTask? retry;

  @override
  State<TranslationSheet> createState() => _TranslationSheetState();
}

class _TranslationSheetState extends State<TranslationSheet>
    with WidgetsBindingObserver {
  final _key = TextEditingController();
  String _lastKeyText = '';
  bool _keyClearedByUser = false;
  bool _staleCleared = false;
  int _credentialVersion = 0;
  bool _notifyingForeground = false;
  late Future<TranslationSettings> _settings = widget.repository.load();
  late bool _useGlossary =
      widget.retry?.useGlossary ??
      widget.reading?.applyGlossaryToTranslations ??
      true;
  bool get _readerChapter =>
      !_batch &&
      widget.chapterIndices.length == 1 &&
      widget.retry == null &&
      widget.onPreview != null;
  late bool _save =
      !_readerChapter || widget.reading?.autoSaveTranslations != false;
  bool _busy = false;
  bool _chat = false;
  bool _queueing = false;
  bool _replaceRetry = false;
  bool _retryChanged = false;
  bool _closed = false;
  late final TranslationSheet _opened;
  late final List<int> _originalSelection;
  int? _requestRevision;
  String? _job;
  TranslationTask? _progress;
  Timer? _timer;
  TranslationIssue? _issue;
  int? _httpStatus;
  String? _issueDetail;

  bool get _batch => widget.text == null;
  late final _chapters = _originalSelection.toSet().toList(growable: false);
  bool get _sameSelection =>
      widget.bookId == _opened.bookId &&
      widget.text == _opened.text &&
      listEquals(_originalSelection, widget.chapterIndices) &&
      identical(widget.service, _opened.service) &&
      identical(widget.repository, _opened.repository) &&
      identical(widget.reading, _opened.reading) &&
      identical(widget.publication, _opened.publication) &&
      identical(widget.retry, _opened.retry);
  late int _count = _chapters.length;
  bool _alreadyQueued = false;
  bool _configuring = false;
  late final SharingOptions? _options;
  late final bool _offerNext;
  Future<NextTranslation?>? _nextReview;
  _FollowingApproval? _nextApproval;
  Future<SharedChapter?>? _review;
  _Approval? _approvalToPublish;
  bool _submitted = false, _publishing = false, _revoked = false;
  SecurityController? _security;
  int? _session;
  ModalRoute<dynamic>? _route;

  bool get _watchConsent => _opened.publication != null || _offerNext;

  bool _retryExisting(TranslationSettings settings) {
    final previous = widget.retry;
    return previous != null &&
        !_replaceRetry &&
        previous.revision == settings.rules.revision &&
        previous.useGlossary == _useGlossary &&
        previous.issue != TranslationIssue.stale;
  }

  bool get _privateQueue {
    final security = SecurityScope.maybeOf(context);
    return widget.reading?.incognito == true ||
        ReadingScope.maybeOf(context)?.incognito == true ||
        security?.sealed == true ||
        security?.session.adultLocked == true;
  }

  bool get _activeReview =>
      mounted &&
      !_closed &&
      !_revoked &&
      _sameSelection &&
      !_batch &&
      widget.chapterIndices.length == 1 &&
      widget.retry == null &&
      widget.reading?.incognito == false &&
      _security?.sealed != true &&
      _session == _security?.coverSession;

  bool get _visibleReview =>
      _route?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _key.addListener(_keyChanged);
    _opened = widget;
    _originalSelection = List<int>.unmodifiable(widget.chapterIndices);
    _options = widget.reading?.sharedTranslation;
    _offerNext =
        widget.reading?.queueNextTranslation == true &&
        widget.reading?.incognito == false &&
        widget.service is FollowingTranslation &&
        !_batch &&
        widget.chapterIndices.length == 1 &&
        widget.retry == null;
    if (_watchConsent) {
      WidgetsBinding.instance.addObserver(this);
      widget.reading?.addListener(_checkPublication);
    }
  }

  @override
  void didUpdateWidget(TranslationSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_sameSelection) {
      _abort();
      _key.clear();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_watchConsent) return;
    final owner = SecurityScope.maybeOf(context);
    if (_route == null) {
      _security = owner;
      _session = owner?.coverSession;
      _route = ModalRoute.of(context);
      owner?.addListener(_checkPublication);
    } else if (!identical(owner, _security)) {
      _revoked = true;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) _revoke();
  }

  void _checkPublication() {
    if (!_activeReview ||
        _offerNext && !_nextPermitted ||
        widget.publication != null && !_permitted) {
      _revoke();
    }
  }

  void _revoke() {
    if (_revoked || !mounted) return;
    setState(() {
      _revoked = true;
      _nextApproval = null;
      if (!_submitted) _approvalToPublish = null;
    });
  }

  void _approveNext(_FollowingApproval? approval) {
    if (_canQueueNext && !_submitted) setState(() => _nextApproval = approval);
  }

  void _approve(_Approval? approval) {
    if (_canPublish && !_submitted) {
      setState(() => _approvalToPublish = approval);
    }
  }

  Future<void> _dismiss(TranslationService service, String id) async {
    try {
      await service.control(TranslationAction.dismiss, id: id);
    } catch (_) {
      // The sheet may already be gone. A failed cleanup must never resubmit.
    }
  }

  void _forgetJob() {
    _timer?.cancel();
    final id = _job;
    _job = null;
    _requestRevision = null;
    _progress = null;
    if (id != null) unawaited(_dismiss(_opened.service, id));
  }

  void _keyChanged() {
    final next = _key.text;
    if (_lastKeyText.trim().isNotEmpty && next.trim().isEmpty) {
      _keyClearedByUser = true;
    } else if (next.trim().isNotEmpty) {
      _keyClearedByUser = false;
      _staleCleared = false;
    }
    _lastKeyText = next;
  }

  void _reportForegroundNotice({
    required OperationStatus status,
    int? done,
    int? total,
    String? detail,
  }) {
    if (!mounted || _privateQueue) return;
    final s = context.l10n;
    if (status == OperationStatus.running) {
      _notifyingForeground = true;
      final jobId = _job;
      unawaited(
        operationNotifications.report(
          OperationNotice(
            id: 'translation',
            kind: OperationKind.translation,
            status: OperationStatus.running,
            channel: s.translation,
            title: s.translateChapter,
            detail:
                detail ??
                (total != null && total > 0
                    ? s.savedTranslationProgress(done ?? 0, total)
                    : s.savedTranslationPreparing),
            completed: total != null && total > 0 ? done : null,
            total: total != null && total > 0 ? total : null,
            controls: jobId == null
                ? null
                : OperationControls(
                    cancel: (
                      label: s.cancel,
                      run: () async {
                        if (_closed || !mounted || _job != jobId) return false;
                        _abort();
                        if (mounted &&
                            ModalRoute.isCurrentOf(context) == true) {
                          Navigator.pop(context);
                        }
                        return true;
                      },
                    ),
                  ),
          ),
        ),
      );
      return;
    }
    if (!_notifyingForeground) return;
    _notifyingForeground = false;
    if (status == OperationStatus.cancelled) {
      unawaited(operationNotifications.clear('translation'));
      return;
    }
    unawaited(
      operationNotifications.report(
        OperationNotice(
          id: 'translation',
          kind: OperationKind.translation,
          status: status,
          channel: s.translation,
          title: s.translateChapter,
          detail:
              detail ??
              (status == OperationStatus.completed
                  ? s.savedTranslationSaved
                  : s.savedTranslationFailed),
        ),
      ),
    );
  }

  void _clearForegroundNotice() {
    if (!_notifyingForeground) return;
    _notifyingForeground = false;
    unawaited(operationNotifications.clear('translation'));
  }

  void _abort() {
    if (_closed) return;
    _closed = true;
    _clearForegroundNotice();
    _forgetJob();
  }

  @override
  void dispose() {
    _key.removeListener(_keyChanged);
    if (_watchConsent) {
      WidgetsBinding.instance.removeObserver(this);
      _opened.reading?.removeListener(_checkPublication);
      _security?.removeListener(_checkPublication);
    }
    _abort();
    _key.dispose();
    super.dispose();
  }

  void _reload({bool fromStale = false}) {
    _submitted = false;
    _alreadyQueued = false;
    _approvalToPublish = null;
    _review = null;
    _nextApproval = null;
    _nextReview = null;
    // An approval and any retries apply only to the server the reader saw.
    _forgetJob();
    _lastKeyText = '';
    _key.clear();
    _keyClearedByUser = false;
    _staleCleared = fromStale;
    if (!fromStale) _credentialVersion++;
    _settings = widget.repository.load();
  }

  Future<void> _configure(
    TranslationSettings data, {
    bool origin = false,
    String? language,
  }) async {
    if (_configuring || _busy || _closed) return;
    final server = data.server;
    if (language != null &&
        language == (origin ? server?.source : server?.target)) {
      return;
    }
    final before = _settings;
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    bool current() =>
        mounted &&
        !_closed &&
        identical(before, _settings) &&
        security?.sealed != true &&
        security?.coverSession == session;
    if (!current()) return;
    _configuring = true;
    try {
      final changed = await configureServer(
        context,
        widget.repository,
        server,
        savedModels: data.savedModels,
        choice: language == null || server == null
            ? null
            : (
                provider: server.provider,
                source: origin && language.isNotEmpty
                    ? language
                    : server.source,
                target: !origin && language.isNotEmpty
                    ? language
                    : server.target,
                current: current,
              ),
      );
      if (!mounted || _closed || changed != true) return;
      setState(() {
        _issue = null;
        _httpStatus = null;
        _issueDetail = null;
        _reload();
      });
    } finally {
      _configuring = false;
    }
  }

  void _fail(TranslationIssue issue, {int? httpStatus, String? detail}) {
    if (_closed || !mounted) return;
    _reportForegroundNotice(
      status: issue == TranslationIssue.cancelled
          ? OperationStatus.cancelled
          : OperationStatus.failed,
      detail: translationIssueMessage(context.l10n, issue),
    );
    setState(() {
      _approvalToPublish = null;
      _nextApproval = null;
      if (_job == null) _submitted = false;
      if (_queueing && issue == TranslationIssue.stale) _replaceRetry = true;
      _busy = _queueing = false;
      _issue = issue;
      _httpStatus = httpStatus;
      _issueDetail = detail;
      if (issue == TranslationIssue.stale) _reload(fromStale: true);
    });
  }

  Future<void> _submit(
    TranslationSettings settings, {
    required bool queue,
  }) async {
    if (_busy || _configuring || _closed || queue && (!_save || _count == 0)) {
      return;
    }
    if (!_sameSelection ||
        _retryChanged ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final security = SecurityScope.maybeOf(context);
    final session = security?.coverSession;
    final reading = ReadingScope.maybeOf(context);
    bool approved() =>
        mounted &&
        !_closed &&
        _sameSelection &&
        ModalRoute.isCurrentOf(context) == true &&
        identical(security, SecurityScope.maybeOf(context)) &&
        security?.sealed != true &&
        security?.coverSession == session &&
        (!queue ||
            identical(reading, ReadingScope.maybeOf(context)) &&
                !_privateQueue);
    if (!approved()) return;
    if (queue && widget.retry?.issue == TranslationIssue.interrupted) {
      final s = context.l10n;
      final proceed = await confirmReaderAction(
        context,
        s.translationQueueTitle,
        [
          widget.title ?? widget.retry!.title,
          s.translationInterrupted,
          if (settings.server case final server?) ...[
            server.provider.localizedLabel(s),
            s.readingRuleLanguagePair(server.source, server.target),
          ],
        ].where((line) => line.isNotEmpty).join('\n\n'),
        action: _retryExisting(settings) ? s.retry : s.translationQueue,
      );
      if (!mounted || !proceed || !approved() || _busy) return;
    }
    if (queue ||
        _submitted ||
        !_canPublish ||
        !identical(_approvalToPublish?.settings, settings)) {
      _approvalToPublish = null;
    }
    if (queue ||
        _submitted ||
        !_canQueueNext ||
        !identical(_nextApproval?.settings, settings)) {
      _nextApproval = null;
    }
    _submitted = true;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _queueing = queue;
      _alreadyQueued = false;
      _issue = null;
      _httpStatus = null;
      _issueDetail = null;
    });
    final service = widget.service;
    _chat = settings.server?.provider.usesModel == true;
    try {
      var resolvedKey = _key.text.trim();
      final provider = settings.server?.provider;
      if (resolvedKey.isEmpty &&
          !_keyClearedByUser &&
          !_staleCleared &&
          !kIsWeb &&
          provider != null &&
          !provider.onDevice &&
          provider != TranslationProviderKind.googleTranslate) {
        final saved = await TranslationKeys.load(provider);
        if (!mounted || _closed) return;
        if (saved != null && saved.trim().isNotEmpty) {
          resolvedKey = saved.trim();
          if (_key.text.trim().isEmpty) {
            _lastKeyText = resolvedKey;
            _key.text = resolvedKey;
          }
        }
      }
      if (settings.server?.provider.requiresKey == true &&
          resolvedKey.isEmpty &&
          (_job == null || _progress?.status == TranslationTaskStatus.failed)) {
        _fail(TranslationIssue.credentials);
        return;
      }
      final revision = settings.rules.revision;
      final local = settings.server;
      if (local != null &&
          local.provider.onDevice &&
          (_job == null || _progress?.status == TranslationTaskStatus.failed)) {
        final nano = local.provider == TranslationProviderKind.geminiNano;
        final status = await DeviceTranslation.models(
          local.source,
          local.target,
          nano: nano,
        );
        if (!mounted || _closed) return;
        if (status != DeviceModelState.ready) {
          setState(() {
            _busy = _queueing = _submitted = false;
            _nextApproval = null;
            _approvalToPublish = null;
          });
          notify(context, status.messageForModel(context.l10n, nano: nano));
          return;
        }
      }
      final previous = widget.retry;
      if (!approved()) {
        _fail(TranslationIssue.cancelled);
        return;
      }
      if (previous != null &&
          (previous.foreground ||
              previous.bookId != _opened.bookId ||
              _chapters.length != 1 ||
              previous.chapterIndex != _chapters.single)) {
        _fail(TranslationIssue.stale);
        return;
      }
      final id = _job;
      if (!queue && id != null) {
        // A transport failure during a poll or result fetch leaves the
        // engine job intact. Only retry work the engine marked as failed.
        final retry = _progress?.status == TranslationTaskStatus.failed;
        // If a retry response is lost, check its state before retrying again.
        if (retry) _progress = null;
        final state = retry
            ? await service.control(
                TranslationAction.retry,
                id: id,
                apiKey: resolvedKey,
              )
            : await service.state();
        await _observe(state);
        return;
      }

      final selected = _save ? _chapters.take(_count).toList() : <int>[];
      if (queue) {
        final snapshot = await service.state();
        if (!mounted || _closed) return;
        if (!approved()) {
          _fail(TranslationIssue.cancelled);
          return;
        }
        if (previous != null) {
          final existing = snapshot.tasks
              .where((task) => task.id == previous.id)
              .firstOrNull;
          if (existing == null ||
              existing.foreground ||
              existing.bookId != previous.bookId ||
              existing.chapterIndex != previous.chapterIndex ||
              existing.revision != previous.revision ||
              existing.useGlossary != previous.useGlossary ||
              existing.saved ||
              existing.status != previous.status ||
              existing.issue != previous.issue ||
              existing.done != previous.done ||
              existing.total != previous.total ||
              existing.status != TranslationTaskStatus.failed &&
                  existing.status != TranslationTaskStatus.cancelled) {
            // The queue changed while the sheet was open. A new review must
            // start from its current row, never from this stale retry token.
            setState(() {
              _retryChanged = true;
              _busy = _queueing = false;
              _issue = TranslationIssue.stale;
              _key.clear();
            });
            return;
          }
        }
        final active = snapshot.tasks
            .where((task) => task.bookId == widget.bookId && task.isActive)
            .map((task) => task.chapterIndex)
            .toSet();
        selected.removeWhere(active.contains);
        if (selected.isEmpty) {
          setState(() {
            _busy = _queueing = false;
            _alreadyQueued = true;
          });
          return;
        }
      }

      if (queue && previous != null && _retryExisting(settings)) {
        await service.control(
          TranslationAction.retry,
          id: previous.id,
          apiKey: resolvedKey,
        );
        TranslationNotificationMonitor.kick();
        if (mounted && !_closed) {
          _finish((text: null, queued: 1));
        }
        return;
      }

      if (!approved()) {
        _fail(TranslationIssue.cancelled);
        return;
      }
      final state = await service.submit(
        bookId: _opened.bookId,
        chapterIndices: selected,
        revision: revision,
        text: queue ? null : _opened.text,
        useGlossary: _useGlossary,
        apiKey: resolvedKey,
      );
      if (state.submitted.isEmpty || !queue && state.submitted.length != 1) {
        _fail(TranslationIssue.unavailable);
        return;
      }
      if (queue) {
        TranslationNotificationMonitor.kick();
        if (previous != null && !state.submitted.contains(previous.id)) {
          unawaited(_dismiss(service, previous.id));
        }
        if (mounted && !_closed) {
          _finish((text: null, queued: state.submitted.length));
        }
        return;
      }
      final submitted = state.submitted.single;
      if (_closed || !mounted) {
        await _dismiss(service, submitted);
        return;
      }
      _job = submitted;
      _requestRevision = revision;
      _reportForegroundNotice(status: OperationStatus.running);
      await _observe(state);
    } on TranslationFailure catch (failure) {
      _fail(failure.issue);
    } catch (_) {
      _fail(TranslationIssue.unavailable);
    }
  }

  Future<void> _poll() async {
    if (_closed || !mounted) return;
    try {
      await _observe(await widget.service.state());
    } on TranslationFailure catch (failure) {
      _fail(failure.issue);
    } catch (_) {
      _fail(TranslationIssue.unavailable);
    }
  }

  Future<void> _observe(TranslationSnapshot state) async {
    if (_closed || !mounted) return;
    final task = state.tasks
        .where((entry) => entry.foreground && entry.id == _job)
        .firstOrNull;
    if (task == null ||
        !_sameSelection ||
        task.id.isEmpty ||
        task.bookId != _opened.bookId ||
        task.chapterIndex != (_save ? _chapters.firstOrNull : null) ||
        task.revision != _requestRevision ||
        task.useGlossary != _useGlossary ||
        (!_save && task.saved)) {
      // Never dismiss a task whose metadata belongs to another request.
      if (task != null) _job = null;
      _fail(TranslationIssue.stale);
      return;
    }
    _progress = task;
    switch (task.status) {
      case TranslationTaskStatus.queued:
      case TranslationTaskStatus.running:
        _reportForegroundNotice(
          status: OperationStatus.running,
          done: task.done,
          total: task.total,
        );
        setState(() {});
        _timer = Timer(const Duration(milliseconds: 350), _poll);
      case TranslationTaskStatus.failed:
        _fail(
          task.issue ?? TranslationIssue.unavailable,
          httpStatus: task.httpStatus,
          detail: task.detail,
        );
      case TranslationTaskStatus.cancelled:
        _forgetJob();
        _fail(TranslationIssue.cancelled);
      case TranslationTaskStatus.completed:
        final text = await widget.service.result(task.id);
        if (_closed || !mounted) return;
        if (!_sameSelection || _job != task.id) {
          _fail(TranslationIssue.stale);
          return;
        }
        _reportForegroundNotice(status: OperationStatus.completed);
        if (!task.saved && widget.chapterIndices.isNotEmpty && _save) {
          notify(context, context.l10n.savedTranslationSaveFailed);
        }
        if (!task.saved && _readerChapter) widget.onPreview?.call();
        final following = _nextApproval;
        _nextApproval = null;
        if (task.saved && following != null && text.isNotEmpty) {
          setState(() => _queueing = true);
          await _queueFollowing(following, task);
          if (!mounted || _closed) return;
          _queueing = false;
        }
        final approved = _approvalToPublish;
        if (task.saved && approved != null) {
          _approvalToPublish = null;
          setState(() => _publishing = true);
          await _publish(approved, task, text);
          if (!mounted || _closed) return;
          _publishing = false;
        } else if (task.saved) {
          widget.onSaved?.call(_chat);
        }
        _finish((text: text, queued: 0));
    }
  }

  void _finish(TranslationReceipt receipt) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.pop(context, receipt);
    } else {
      route.navigator?.removeRoute(route, receipt);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<TranslationReceipt>(
    canPop: _closed || !_queueing && !_publishing,
    onPopInvokedWithResult: (popped, _) {
      if (popped) _abort();
    },
    child: _closed || !_sameSelection
        ? Padding(
            padding: Space.sheet,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.l10n.translationStale),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(context.l10n.close),
                ),
              ],
            ),
          )
        : FutureBuilder<TranslationSettings>(
            future: _settings,
            builder: (context, result) {
              final s = context.l10n;
              final data = result.data;
              final theme = Theme.of(context);
              final ready =
                  result.connectionState == ConnectionState.done &&
                  data?.server != null;
              final canSubmit =
                  ready &&
                  !(kIsWeb && data?.server?.provider.requiresKey == true) &&
                  (data?.server?.provider.onDevice != true ||
                      DeviceTranslation.supported);
              final count = _count;
              final privateQueue = _privateQueue;
              final retryExisting = data != null && _retryExisting(data);
              final done = _progress?.done ?? 0;
              final total = _progress?.total ?? 0;
              final checkOnly =
                  _job != null &&
                  _progress?.status != TranslationTaskStatus.failed;
              return SingleChildScrollView(
                padding: Space.sheet,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      _batch ? s.translationQueueTitle : s.translateChapter,
                      style: theme.textTheme.titleLarge,
                    ),
                    if (widget.title case final title?
                        when !_batch || !privateQueue) ...[
                      const SizedBox(height: Space.sm),
                      Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                    ],
                    const SizedBox(height: Space.lg),
                    if (result.hasError)
                      Text(s.readingRuleLoadFailed)
                    else if (result.connectionState != ConnectionState.done)
                      const LinearProgressIndicator()
                    else if (_busy) ...[
                      LinearProgressIndicator(
                        value: total == 0 ? null : done / total,
                      ),
                      const SizedBox(height: Space.sm),
                      Text(
                        _publishing
                            ? s.autoSharePublishing
                            : total == 0
                            ? s.savedTranslationPreparing
                            : s.savedTranslationProgress(done, total),
                      ),
                    ] else if (_batch && privateQueue)
                      Text(s.catalogTextPrivacy)
                    else if (data != null && !checkOnly && !_retryChanged)
                      ..._approval(context, data),
                    if (_alreadyQueued)
                      Semantics(
                        liveRegion: true,
                        child: Text(s.languageFlowAlreadyQueued),
                      ),
                    if (_issue case final issue?) ...[
                      const SizedBox(height: Space.md),
                      Semantics(
                        liveRegion: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              checkOnly
                                  ? s.translationCheckProgress
                                  : _batch && issue == TranslationIssue.tooLarge
                                  ? s.translationQueueLimit
                                  : translationIssueMessage(s, issue),
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                            if (!checkOnly)
                              if (translationDiagnosticLabel(
                                    httpStatus: _httpStatus,
                                    detail: _issueDetail,
                                  )
                                  case final diagnostic?)
                                Padding(
                                  padding: const EdgeInsets.only(
                                    top: Space.xs / 2,
                                  ),
                                  child: Text(
                                    diagnostic,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.error,
                                    ),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: Space.lg),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: Space.sm,
                      runSpacing: Space.xs,
                      children: [
                        TextButton(
                          onPressed: _queueing || _publishing
                              ? null
                              : () {
                                  _abort();
                                  Navigator.pop(context);
                                },
                          child: Text(s.cancel),
                        ),
                        if (result.hasError)
                          FilledButton(
                            onPressed: () => setState(_reload),
                            child: Text(s.retry),
                          ),
                        if (!_busy &&
                            canSubmit &&
                            !privateQueue &&
                            _save &&
                            !_batch &&
                            !checkOnly &&
                            count > 0 &&
                            _approvalToPublish == null &&
                            _nextApproval == null)
                          FilledButton.tonal(
                            onPressed: () => _submit(data!, queue: true),
                            child: Text(s.translationQueue),
                          ),
                        if (!_busy &&
                            canSubmit &&
                            !_retryChanged &&
                            (!_batch || !privateQueue && count > 0))
                          FilledButton(
                            onPressed: () => _submit(data!, queue: _batch),
                            child: Text(
                              checkOnly
                                  ? s.libraryCareCheckJob
                                  : retryExisting
                                  ? s.retry
                                  : _batch
                                  ? s.translationQueueChapters(count)
                                  : _issue == null
                                  ? s.translate
                                  : s.retry,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
  );

  List<Widget> _approval(BuildContext context, TranslationSettings data) {
    final s = context.l10n;
    final server = data.server;
    final previous = widget.retry ?? _progress;
    return [
      if (previous != null) ...[
        Semantics(
          liveRegion: true,
          child: Text(
            _batch && !_retryExisting(data)
                ? s.libraryCareFreshJob
                : s.libraryCareRetryJob,
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        if (previous.issue == TranslationIssue.interrupted)
          Text(s.translationInterrupted)
        else if (previous.status == TranslationTaskStatus.cancelled)
          Text(s.savedTranslationCancelled),
        if (previous.total > 0 && previous.done > 0)
          Text(
            s.libraryCarePriorProgress(
              s.formatNumber(previous.done),
              s.formatNumber(previous.total),
            ),
          ),
        const SizedBox(height: Space.md),
      ],
      ActionTile(
        icon: Icons.translate_rounded,
        title: server?.provider.localizedLabel(s) ?? s.readingRuleServer,
        subtitle: server == null
            ? s.readingRuleNotConfigured
            : [
                if (server.model.isNotEmpty) server.model,
                s.readingRuleLanguagePair(server.source, server.target),
              ].join(' · '),
        onTap: () => _configure(data),
      ),
      if (server != null) ...[
        ReaderTranslationLanguages(
          server: server,
          onSelect: (origin, tag) =>
              _configure(data, origin: origin, language: tag),
        ),
        if (_batch && _chapters.length > 1)
          Wrap(
            spacing: Space.sm,
            children: [
              for (final size in [
                1,
                for (final preset in [5, 10, 25])
                  if (preset < _chapters.length) preset,
                _chapters.length,
              ])
                ChoiceChip(
                  selected: _count == size,
                  label: Text(
                    size == 1
                        ? s.savedTranslationChapter(_chapters.first + 1)
                        : size == _chapters.length
                        ? s.selectAll
                        : s.languageFlowFirstChapters(size),
                  ),
                  onSelected: (_) => setState(() {
                    _count = size;
                    _alreadyQueued = false;
                    _issue = null;
                  }),
                ),
            ],
          ),
        if (_batch && _chapters.length == 1 && widget.title == null)
          Text(s.savedTranslationChapter(_chapters.first + 1)),
        if (_batch && _count > 1)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(s.languageFlowFirstChapters(_count)),
            subtitle: Text(s.libraryCareBatchScope),
            children: [
              SizedBox(
                height: MediaQuery.sizeOf(context).height * .24,
                child: ListView.builder(
                  key: ValueKey(_count),
                  primary: false,
                  itemCount: _count,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: Space.xs),
                    child: Text(
                      s.savedTranslationChapter(_chapters[index] + 1),
                    ),
                  ),
                ),
              ),
            ],
          ),
        const SizedBox(height: Space.md),
        if (server.provider.onDevice)
          Text(
            !DeviceTranslation.supported
                ? s.deviceUnsupported
                : server.provider == TranslationProviderKind.geminiNano
                ? s.deviceNanoHint
                : s.deviceLocal,
          )
        else
          Text(
            _batch
                ? s.translationBatchApproval(server.origin)
                : s.translationApproval(server.origin),
          ),
        if (_batch &&
            !server.provider.onDevice &&
            server.tuning?.hideBatchWarning != true) ...[
          const SizedBox(height: Space.sm),
          Text(s.tuningWarning, style: Theme.of(context).textTheme.bodySmall),
        ],
        if (_readerChapter)
          SwitchListTile.adaptive(
            key: const Key('save-chapter-translation'),
            contentPadding: EdgeInsets.zero,
            title: Text(s.chapterLanguageSaveThis),
            subtitle: _save ? null : Text(s.chapterLanguageTemporary),
            value: _save,
            onChanged: (enabled) => setState(() {
              _forgetJob();
              _approvalToPublish = null;
              _nextApproval = null;
              _issue = null;
              _save = enabled;
            }),
          ),
        if (data.rules.entries.any(
          (entry) =>
              entry.enabled &&
              entry.kind == RuleKind.glossary &&
              (entry.bookId == null || entry.bookId == widget.bookId),
        ))
          SwitchListTile(
            title: Text(s.translationUseGlossary),
            contentPadding: EdgeInsets.zero,
            value: _useGlossary,
            onChanged: (value) => setState(() {
              _forgetJob();
              _approvalToPublish = null;
              _nextApproval = null;
              _issue = null;
              _useGlossary = value;
            }),
          ),
        const SizedBox(height: Space.md),
        TranslationCredentials(
          key: ValueKey(('translation-credentials', _credentialVersion)),
          fieldKey: const ValueKey('translation-key'),
          server: server,
          controller: _key,
          helperText: _batch ? s.translationBatchKeyHint : s.translationKeyHint,
        ),
        if (_save && !_submitted && _canQueueNext) _followingChoice(data),
        if (_save &&
            !_submitted &&
            _canPublish &&
            _eligibleEngine(server.provider))
          _publicationChoice(data, server),
      ],
    ];
  }
}
