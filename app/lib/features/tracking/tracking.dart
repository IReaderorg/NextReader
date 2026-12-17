import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../design/controls.dart';
import '../../platform/secure_vault.dart';
import 'data/anilist.dart';
import 'data/authorization.dart';
import 'data/kitsu.dart';
import 'data/manga_updates.dart';
import 'data/my_anime_list.dart';
import 'data/my_novel_list.dart';
import 'data/tracker_http.dart';
import 'data/tracking_store.dart';
import 'domain/manage_tracking.dart';
import 'domain/tracking.dart';
import 'presentation/tracking_page.dart';

final _revision = ValueNotifier<int>(0);
const _http = TrackerHttp();
final _tracking = ManageTracking(
  TrackingStore(PlatformVault('nextreader_tracking')),
  (tracker, origin) => switch (tracker) {
    Tracker.aniList => const AniList(_http),
    Tracker.myAnimeList => const MyAnimeList(_http),
    Tracker.kitsu => const Kitsu(_http),
    Tracker.mangaUpdates => const MangaUpdates(_http),
    Tracker.myNovelList => MyNovelList(
      origin ?? (throw TrackIssue.rejected),
      _http,
    ),
  },
  onChanged: () => _revision.value++,
);

Listenable get trackingChanges => _revision;
bool get trackingSupported =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.windows);

Future<bool> isTracked(int bookId) async {
  if (!trackingSupported) return false;
  try {
    return await _tracking.isTracked(bookId);
  } on TrackIssue {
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
  await _tracking.record(bookId, chapter, chapterCount, incognito: incognito);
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
    notify(context, 'Open the Android or Windows app to use tracking.');
    return;
  }
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => TrackingPage(
        manage: _tracking,
        createSignIn: TrackerAuthorization.new,
        book: book,
      ),
    ),
  );
}
