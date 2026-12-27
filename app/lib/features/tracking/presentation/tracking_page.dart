import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../design/controls.dart';
import '../../../design/theme.dart';
import '../../../l10n/app_strings.dart';
import '../../security/security_controller.dart' show SecurityScope;
import '../domain/tracking.dart';

part 'account_sheet.dart';
part 'book_sheet.dart';
part 'tracking_controls.dart';
part 'tracking_sync.dart';
part 'tracked_books.dart';
part 'tracking_progress.dart';

final class TrackingBook {
  const TrackingBook({
    required this.id,
    required this.title,
    required this.chapter,
    required this.chapterCount,
  });
  final int id;
  final String title;
  final int chapter;
  final int chapterCount;

  TrackedBook get _snapshot =>
      (id: id, title: title, chapter: chapter, chapterCount: chapterCount);
}

class TrackingPage extends StatefulWidget {
  const TrackingPage({
    super.key,
    required this.service,
    required this.createBrowser,
    this.book,
  });
  final TrackingService service;
  final TrackerBrowser Function() createBrowser;
  final TrackingBook? book;
  @override
  State<TrackingPage> createState() => _TrackingPageState();
}

class _TrackingPageState extends State<TrackingPage> {
  Future<List<TrackerInfo>>? _accounts;
  GlobalKey<_TrackerSheet<StatefulWidget>>? _panel;
  _TrackerSyncRoutes? _syncRoutes;

  void _reload() => setState(() => _accounts = null);

  void _expirePanel() {
    _syncRoutes?.expire();
    _syncRoutes = null;
    final key = _panel;
    if (key == null) return;
    _panel = null;
    final state = key.currentState;
    if (state != null) {
      state._expire();
    } else {
      // A sheet can have been pushed but not yet built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        key.currentState?._expire();
      });
    }
  }

  @override
  void dispose() {
    _expirePanel();
    super.dispose();
  }

  @override
  void didUpdateWidget(TrackingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.book?._snapshot;
    final next = widget.book?._snapshot;
    if (!identical(widget.service, oldWidget.service) ||
        next?.id != before?.id ||
        next?.title != before?.title) {
      _expirePanel();
      _accounts = null;
    } else if (next != null && next != before && _panel != null) {
      final panel = _panel!.currentState;
      if (panel is _EditTrackingState) {
        panel._bookChanged(next);
      } else if (panel == null) {
        _expirePanel();
      } else if (panel.involvesBook) {
        panel._retireReview();
      }
    }
  }

  Future<void> _open(TrackerInfo info) async {
    if (_panel != null || ModalRoute.isCurrentOf(context) != true) return;
    final book = widget.book;
    final service = widget.service;
    if (book != null &&
        info.connected &&
        !info.unreadable &&
        _trackingPrivate(context)) {
      notify(context, context.l10n.catalogTextPrivacy);
      return;
    }
    final key = GlobalKey<_TrackerSheet<StatefulWidget>>();
    final Widget panel;
    if (info.unreadable) {
      panel = _ManageAccount(info, service, key: key);
    } else if (!info.connected) {
      final browser = widget.createBrowser();
      // A grant can arrive during the sheet's reverse animation, before dispose.
      panel = PopScope<bool>(
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) browser.cancel();
        },
        child: _Connect(info, service, browser, key: key),
      );
    } else if (book == null) {
      panel = _ManageAccount(info, service, key: key);
    } else if (info.link == null) {
      panel = _LinkTitle(info, service, book, key: key);
    } else {
      panel = _EditTracking(info, service, book, key: key);
    }
    _panel = key;
    try {
      await sheet<bool>(context, panel, enableDrag: panel is! _EditTracking);
    } finally {
      if (mounted && identical(_panel, key)) {
        _panel = null;
        _reload();
      }
    }
  }

  Future<void> _openSync() async {
    final service = widget.service;
    if (service is! TrackerSync ||
        _syncRoutes != null ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    final routes = _TrackerSyncRoutes();
    _syncRoutes = routes;
    try {
      await routes.open(
        context,
        _TrackingSyncPage(service, service as TrackerSync, routes),
      );
    } finally {
      routes.expire();
      if (mounted && identical(_syncRoutes, routes)) {
        _syncRoutes = null;
        _reload();
      }
    }
  }

  String _description(TrackerInfo info) {
    final strings = context.l10n;
    if (info.unreadable) return strings.trackerUnreadable;
    if (!info.connected) {
      return info.issue == null
          ? strings.trackerConnectAccount
          : _message(strings, info.issue!);
    }
    final link = info.link;
    final detail = link?.last?.label(strings) ?? strings.trackerLocally;
    return [
      if (info.issue case final problem?) _message(strings, problem),
      if (widget.book == null)
        strings.trackerAccount(info.name, strings.trackerLinked(info.count))
      else ...[
        strings.trackerConnectedAs(info.name),
        if (link == null)
          strings.trackerFind(info.destination(strings))
        else ...[
          link.title.title,
          link.automatic ? strings.trackerAutoStatus(detail) : detail,
        ],
      ],
    ].join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final book = widget.book;
    final theme = Theme.of(context);
    final strings = context.l10n;
    return Scaffold(
      appBar: AppBar(
        title: Text(strings.tracking),
        actions: [
          IconButton(
            tooltip: strings.refresh,
            onPressed: _reload,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: SafeArea(
        child: FutureBuilder<List<TrackerInfo>>(
          future: _accounts ??= widget.service.accounts(bookId: book?.id),
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return EmptyPanel(
                title: strings.trackerLoadFailed,
                message: _message(strings, _failure(snapshot.error)),
                action: FilledButton(
                  onPressed: _reload,
                  child: Text(strings.retry),
                ),
              );
            }
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: Space.rail),
                child: ListView(
                  padding: const EdgeInsets.all(Space.page),
                  children: [
                    if (book != null) ...[
                      Text(book.title, style: theme.textTheme.titleLarge),
                      const SizedBox(height: Space.sm),
                    ],
                    Text(
                      book == null
                          ? strings.trackerSummary
                          : strings.trackerBookSummary,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: Space.xl),
                    if (book == null && widget.service is TrackerSync)
                      ActionTile(
                        icon: Icons.sync_rounded,
                        title: strings.trackingExtraSettings,
                        subtitle: strings.trackingExtraManual,
                        onTap: _openSync,
                      ),
                    SettingsGroup(
                      children: [
                        for (final info in snapshot.requireData)
                          ActionTile(
                            icon: info.link != null
                                ? Icons.link_rounded
                                : info.connected
                                ? Icons.check_circle_outline_rounded
                                : Icons.add_circle_outline_rounded,
                            title: info.tracker.display(strings),
                            subtitle: _description(info),
                            onTap: () => _open(info),
                          ),
                      ],
                    ),
                    const SizedBox(height: Space.lg),
                    Text(
                      strings.trackerPrivacy,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
