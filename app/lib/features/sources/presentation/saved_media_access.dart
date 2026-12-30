import 'package:material_ui/material_ui.dart';

import '../../../design/chapter_body.dart' show ReadingScope;
import '../../../l10n/app_strings.dart';
import '../../../settings.dart' show LibraryMode, ReadingPreferences;
import '../../downloads/download_services.dart' show DownloadScope;
import '../../security/security_controller.dart'
    show SecurityController, SecurityScope;
import '../domain/registry.dart' show SourceRegistry;
import '../domain/saved_media.dart' show SavedMedia, SavedMediaStore;
import '../domain/source.dart' show Source;

typedef SavedMediaAccess = ({
  SavedMediaStore store,
  SourceRegistry registry,
  ReadingPreferences reading,
  SecurityController security,
  int session,
});

SavedMediaAccess? savedMediaAccess(
  BuildContext context, {
  bool watchReading = true,
}) {
  final reading = watchReading
      ? ReadingScope.maybeOf(context)
      : context.getInheritedWidgetOfExactType<ReadingScope>()?.notifier;
  final security = SecurityScope.maybeOf(context);
  final registry = context
      .dependOnInheritedWidgetOfExactType<DownloadScope>()
      ?.downloads
      .registry;
  final Object? store = registry?.repository;
  if (reading == null ||
      reading.incognito ||
      security == null ||
      security.sealed ||
      registry == null ||
      store is! SavedMediaStore) {
    return null;
  }
  return (
    store: store,
    registry: registry,
    reading: reading,
    security: security,
    session: security.coverSession,
  );
}

extension SavedMediaLookup on SavedMediaAccess {
  bool get current =>
      !security.sealed &&
      security.coverSession == session &&
      !reading.incognito;

  Source? installationFor(String id) {
    final entry = registry.find(id);
    if (!current ||
        entry == null ||
        !entry.enabled ||
        entry.source.adult ||
        entry.source.sha256.isEmpty) {
      return null;
    }
    return entry.source;
  }

  Source? sourceFor(String id, Uri url) {
    final source = installationFor(id);
    if (source == null ||
        url.scheme != 'https' ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        source.base.origin != url.origin ||
        !source.effectiveOrigins.contains(url.origin)) {
      return null;
    }
    return source;
  }
}

String? savedMediaSourceName(BuildContext context, SavedMedia item) =>
    savedMediaAccess(context)?.sourceFor(item.sourceId, item.url)?.name;

/// Presentation only. The engine filters and pages the saved catalog.
LibraryMode savedMediaLayout(String kind) => switch (kind) {
  'manga' ||
  'manhwa' ||
  'manhua' ||
  'comic' ||
  'webtoon' ||
  'cbz' => LibraryMode.manga,
  'movie' || 'film' || 'video' => LibraryMode.movies,
  'series' || 'serial' || 'anime' || 'tv' || 'tv_series' => LibraryMode.series,
  'audio' || 'podcast' || 'audiobook' || 'radio' => LibraryMode.audio,
  _ => LibraryMode.universal,
};

(IconData, String) savedMediaKind(AppStrings s, String kind) =>
    switch (savedMediaLayout(kind)) {
      LibraryMode.manga => (Icons.collections_outlined, s.savedMediaComic),
      LibraryMode.movies ||
      LibraryMode.series => (Icons.movie_outlined, s.savedMediaVideo),
      LibraryMode.audio => (Icons.headphones_rounded, s.savedMediaAudio),
      _ => switch (kind) {
        'article' ||
        'rich_article' ||
        'epub' ||
        'pdf' => (Icons.article_outlined, s.savedMediaDocument),
        'broadcast' || 'live' => (Icons.live_tv_rounded, s.savedMediaBroadcast),
        _ => (Icons.perm_media_outlined, s.savedMediaMixed),
      },
    };
