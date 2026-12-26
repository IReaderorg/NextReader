part of 'app_strings.dart';

extension PersonalStrings on AppStrings {
  String get personalBookmarks =>
      _text('personal.bookmarks', 'Review chapter bookmarks');
  String personalBookmarksHeld(int count) => _text(
    'personal.bookmarksHeld',
    'Bookmark changes held for review · {0}',
    [formatNumber(count)],
  );
  String get personalBookmarksHint => _text(
    'personal.bookmarksHint',
    'Compare bookmarks for matching chapters, even before your first sync.',
  );
  String get personalBookmarksFetch => _text(
    'personal.bookmarksFetch',
    'Read the sync file from this destination to compare bookmarks? Each page you request reads the file again. Previewing makes no changes.',
  );
  String get personalBookmarksUnavailable => _text(
    'personal.bookmarksUnavailable',
    'Update Omnira or the reader server to review bookmark differences.',
  );
  String get personalBookmarksMatch => _text(
    'personal.bookmarksMatch',
    'No bookmark differences found for matching chapters.',
  );
  String personalBookmarksRange(int first, int last, int total) => _text(
    'personal.bookmarksRange',
    'Differences {0}–{1} of {2}',
    [formatNumber(first), formatNumber(last), formatNumber(total)],
  );
  String get personalBookmarksChoose => _text(
    'personal.bookmarksChoose',
    'Choose which bookmarks to change. Tap a choice again to clear it. Apply or clear your choices before changing pages.',
  );
  String get personalBookmarkHere => _text(
    'personal.bookmarkHere',
    'This device has a bookmark. The destination has none.',
  );
  String get personalBookmarkThere => _text(
    'personal.bookmarkThere',
    'The destination has a bookmark. This device has none.',
  );
  String get personalBookmarkKeep =>
      _text('personal.bookmarkKeep', 'Keep on both');
  String get personalBookmarkRemove =>
      _text('personal.bookmarkRemove', 'Remove from both');
  String personalBookmarksCounts(int keep, int remove) => _text(
    'personal.bookmarksCounts',
    'Keep {0} · Remove {1}',
    [formatNumber(keep), formatNumber(remove)],
  );
  String get personalBookmarksReview =>
      _text('personal.bookmarksReview', 'Review changes');
  String get personalBookmarksApplyHint => _text(
    'personal.bookmarksApplyHint',
    'Only the bookmarks below will change. Omnira updates the destination’s sync file only if needed. No chapter text is uploaded.',
  );
  String get personalBookmarksApplied =>
      _text('personal.bookmarksApplied', 'Bookmark changes applied.');

  String get personalCommunity =>
      _text('personal.community', 'Community & leaderboard backend');
  String get personalCommunityDescription => _text(
    'personal.communityDescription',
    'Accounts, reviews, public profiles and Discord sharing. Personal sync has its own destination.',
  );
  String get personalRestore =>
      _text('personal.restore', 'Use IReader defaults');
  String get personalRestoreConfirm => _text(
    'personal.restoreConfirm',
    'Replace the community projects and proxy with the defaults in this build? You may need to sign in again. Your library stays on this device.',
  );
  String personalStatus(String v0) =>
      _text('personal.status', 'Sync status · {0}', [v0]);
  String get personalPending =>
      _text('personal.pending', 'Local changes pending');
  String get personalConnect =>
      _text('personal.connect', 'Connect your account to start syncing.');
  String get personalScope => _text(
    'personal.scope',
    'Use the same account on both devices. Only matching books receive updates. Keep a backup to restore missing books or local files.',
  );
  String personalSummary(String v0) => _text(
    'personal.summary',
    'Sync complete. Local changes applied · {0}',
    [v0],
  );
  String get personalConflict => _text(
    'personal.conflict',
    'This document changed or cannot be replaced safely. Check for duplicate files and sync again after reviewing the destination.',
  );
  String get personalUncertain => _text(
    'personal.uncertain',
    'The server may have received this change. Check the destination before trying again.',
  );
  String get personalAccount => _text(
    'personal.account',
    'Reconnect this destination and check account permissions.',
  );
  String get personalSchema => _text(
    'personal.schema',
    'Create the sync_manifest table in your personal database first.',
  );
  String get personalInvalid => _text(
    'personal.invalid',
    'Check the destination, selected content and document format.',
  );
  String get personalPaused => _text(
    'personal.paused',
    'Sync is paused while privacy protection is active.',
  );
  String get personalDatabase =>
      _text('personal.database', 'Personal Supabase database');
  String get personalCopySql => _text('personal.copySql', 'Copy SQL');
  String get personalGuide => _text(
    'personal.guide',
    'Create a new Supabase project. Run the copied SQL in SQL Editor once. Create a user under Authentication. Enter the project URL and publishable or anon key, save, then sign in.',
  );
  String get personalRls => _text(
    'personal.rls',
    'Existing IReader projects may allow public reads. Check access policies before uploading. Never enter a secret or service role key.',
  );
  String get personalShare => _text(
    'personal.share',
    'Share the project URL and public client key only? Sign-in details stay on this device.',
  );
  String get personalLink => _text('personal.link', 'Use community sign-in');
  String personalLinkHint(String v0) => _text(
    'personal.linkHint',
    'Use the signed-in account on {0} for personal sync? This requires access to your own sync_manifest row. No reading data is sent until you sync.',
    [v0],
  );
  String personalTestHint(String v0) => _text(
    'personal.testHint',
    'Send the public key to {0} to check access? This does not read or upload books.',
    [v0],
  );
  String get personalReachable => _text(
    'personal.reachable',
    'Project reachable. Access to reading data requires sign-in.',
  );
  String get personalChange => _text(
    'personal.change',
    'Changing destination turns off automatic sync and resets content selection. Saved books stay on this device.',
  );
  String get personalForget => _text(
    'personal.forget',
    'Forget this connection on this device? Books and remote files are kept.',
  );
  String get personalDav => _text(
    'personal.dav',
    'Enter the HTTPS folder for sync_manifest.json. The app password will be saved in the device vault.',
  );
  String get personalDrive => _text(
    'personal.drive',
    'Use the linked Google Drive account and its private app folder for sync_manifest.json? Other apps may have a separate folder.',
  );
  String get personalContent => _text('personal.content', 'Sync content');
  String get personalBooks => _text('personal.books', 'Sync books library');
  String get personalBooksHint =>
      _text('personal.booksHint', 'Book details, favorites and categories');
  String get personalChapters =>
      _text('personal.chapters', 'Sync chapter status');
  String get personalChaptersHint => _text(
    'personal.chaptersHint',
    'Titles, read status, bookmarks and last page',
  );
  String get personalText =>
      _text('personal.text', 'Sync chapter content (full text)');
  String get personalTextHint => _text(
    'personal.textHint',
    'Downloaded text chapters from linked books. The entire document is limited to 8 MiB.',
  );
  String get personalProgress =>
      _text('personal.progress', 'Reading progress and history');
  String get personalProgressHint => _text(
    'personal.progressHint',
    'Positions, last read dates, time, streaks and reading totals',
  );
  String get personalTracking => _text('personal.tracking', 'Novel tracking');
  String get personalTrackingHint => _text(
    'personal.trackingHint',
    'Linked titles, scores and reading status. Sign in to each tracker separately. Imported links start in manual mode.',
  );
  String get personalReaderHint => _text(
    'personal.readerHint',
    'Font size, line height, spacing, indentation and immersive mode. Cloud settings take priority on the first sync.',
  );
  String get personalSettings => _text('personal.settings', 'Sync settings');
  String get personalLaunch =>
      _text('personal.launch', 'Auto-sync on app launch');
  String get personalChanges => _text('personal.changes', 'Sync after changes');
  String get personalChangesHint => _text(
    'personal.changesHint',
    'Sync selected changes while the app is open.',
  );
  String get personalWifi => _text('personal.wifi', 'Sync on Wi-Fi only');
  String get personalWifiHint => _text(
    'personal.wifiHint',
    'Require Wi-Fi before starting an automatic transfer.',
  );
  String get personalAutomatic =>
      _text('personal.automatic', 'Allow automatic transfers?');
  String personalConsent(String v0) => _text(
    'personal.consent',
    'Exchange the selected data with {0}? Newer positions can update matching books. Turning off a switch leaves previously uploaded data on the server.',
    [v0],
  );
  String get personalAutomaticError => _text(
    'personal.automaticError',
    'Automatic sync paused. Open Sync & Cloud Backup to review your settings.',
  );
  String get personalStopped =>
      _text('personal.stopped', 'Automatic personal sync is off.');
}
