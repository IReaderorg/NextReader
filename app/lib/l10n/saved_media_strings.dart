part of 'app_strings.dart';

extension SavedMediaStrings on AppStrings {
  String get savedMediaTitle => _text(
    'savedMedia.title',
    'Saved media',
  );
  String get savedMediaOpen => _text(
    'savedMedia.open',
    'Open saved media',
  );
  String get savedMediaSave => _text(
    'savedMedia.save',
    'Save to library',
  );
  String get savedMediaAdded => _text(
    'savedMedia.added',
    'Saved to the media shelf in Library.',
  );
  String get savedMediaRetry => _text(
    'savedMedia.retry',
    'Retry media lookup',
  );
  String get savedMediaPrivate => _text(
    'savedMedia.private',
    'Saved media is hidden while the app is locked or incognito mode is on.',
  );
  String get savedMediaSearch => _text(
    'savedMedia.search',
    'Search saved media',
  );
  String get savedMediaEmpty => _text(
    'savedMedia.empty',
    'No saved media yet',
  );
  String get savedMediaHint => _text(
    'savedMedia.hint',
    'Open a title in Sources and save it here. Saving a title keeps a link on this device. Downloads are separate.',
  );
  String get savedMediaNoResults => _text(
    'savedMedia.noResults',
    'No matching titles',
  );
  String get savedMediaTrySearch => _text(
    'savedMedia.trySearch',
    'Try another title or clear the search.',
  );
  String get savedMediaFailed => _text(
    'savedMedia.failed',
    'Couldn’t load saved media.',
  );
  String savedMediaPage(int number) => _text(
    'savedMedia.page',
    'Page {0}',
    [formatNumber(number)],
  );
  String get savedMediaPosition => _text(
    'savedMedia.position',
    'Progress saved',
  );
  String get savedMediaUnavailable => _text(
    'savedMedia.unavailable',
    'Source unavailable',
  );
  String get savedMediaMissing => _text(
    'savedMedia.missing',
    'The original source or title is unavailable. This item will stay on your shelf.',
  );
  String get savedMediaRemove => _text(
    'savedMedia.remove',
    'Remove from shelf',
  );
  String savedMediaConfirm(String title) => _text(
    'savedMedia.confirm',
    'Remove “{0}” and its illustrated reading position and bookmarks? Offline media and downloads will stay on this device.',
    [title],
  );
  String get savedMediaRemoved => _text(
    'savedMedia.removed',
    'Removed from saved media.',
  );
  String get savedMediaComic => _text(
    'savedMedia.comic',
    'Illustrated',
  );
  String get savedMediaVideo => _text(
    'savedMedia.video',
    'Video',
  );
  String get savedMediaAudio => _text(
    'savedMedia.audio',
    'Audio',
  );
  String get savedMediaDocument => _text(
    'savedMedia.document',
    'Document',
  );
  String get savedMediaBroadcast => _text(
    'savedMedia.broadcast',
    'Broadcast',
  );
  String get savedMediaMixed => _text(
    'savedMedia.mixed',
    'Media',
  );
}
