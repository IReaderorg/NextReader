import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../bridge/engine.dart' show useTestStores;
import '../../design/controls.dart';
import '../../l10n/app_strings.dart';
import 'data/authorization.dart';
import 'data/tracking_store.dart';
import 'domain/tracking.dart';
import 'presentation/tracking_page.dart';

final _revision = ValueNotifier<int>(0);
final _engine = EngineTrackingService(onChanged: () => _revision.value++);

@visibleForTesting
TrackingService? testTrackingService;

TrackingService get _tracking => useTestStores && testTrackingService != null
    ? testTrackingService!
    : _engine;

Listenable get trackingChanges => _revision;
bool get trackingSupported =>
    kIsWeb ||
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.windows;

Future<bool> isTracked(int bookId) async {
  if (!trackingSupported) return false;
  try {
    return (await _tracking.accounts(bookId: bookId))
        .any((account) => account.link != null);
  } on TrackingFailure {
    return false;
  }
}

Future<void> recordTrackingProgress({
  required int bookId,
  required int chapter,
  required int chapterCount,
  required bool incognito,
}) async {
  if (!trackingSupported || incognito) return;
  try {
    await _tracking.record(
      bookId: bookId,
      chapter: chapter,
      total: chapterCount,
      incognito: incognito,
    );
  } on TrackingFailure {
    // An optional provider update must never interrupt reading or be replayed.
  }
}

Future<void> showTrackingSettings(BuildContext context) => _open(context);

Future<void> showBookTracking(
  BuildContext context, {
  required int bookId,
  required String title,
  required int chapter,
  required int chapterCount,
}) => _open(
  context,
  TrackingBook(
    id: bookId,
    title: title,
    chapter: chapter,
    chapterCount: chapterCount,
  ),
);

Future<void> _open(BuildContext context, [TrackingBook? book]) async {
  if (!trackingSupported) {
    notify(context, context.l10n.trackerUnsupported);
    return;
  }
  final service = _tracking;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => TrackingPage(
        service: service,
        createBrowser: () => TrackerAuthorization(service),
        book: book,
      ),
    ),
  );
}
