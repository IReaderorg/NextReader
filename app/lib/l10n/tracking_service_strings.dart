part of 'app_strings.dart';

extension TrackingServiceStrings on AppStrings {
  String get trackerAniList => _text('trackingService.aniList', 'AniList');
  String get trackerMyAnimeList =>
      _text('trackingService.myAnimeList', 'MyAnimeList');
  String get trackerKitsu => _text('trackingService.kitsu', 'Kitsu');
  String get trackerMangaUpdates =>
      _text('trackingService.mangaUpdates', 'MangaUpdates');
  String get trackerMyNovelList =>
      _text('trackingService.myNovelList', 'MyNovelList');
  String get trackerUnsupported => _text(
    'trackingService.unsupported',
    'Open the Android, Windows or web app to use tracking.',
  );
  String get trackerConnectedAccounts =>
      _text('trackingService.connectedAccounts', 'Manage connected accounts');
  String get trackerSettings => _text(
    'trackingService.settings',
    'Sync reading progress with AniList & MAL',
  );
  String get trackerHold => _text('trackingService.hold', 'On hold');
  String get trackerDropped => _text('trackingService.dropped', 'Dropped');
  String get trackerPlanned => _text('trackingService.planned', 'Plan to read');
  String get trackerRepeating =>
      _text('trackingService.repeating', 'Rereading');
  String get trackerUnavailable => _text(
    'trackingService.unavailable',
    'Unable to reach this service. Check your connection and try again.',
  );
  String get trackerCredentials => _text(
    'trackingService.credentials',
    'Authorization failed. Check your token or sign in again.',
  );
  String get trackerBusy =>
      _text('trackingService.busy', 'The service is busy. Try again later.');
  String get trackerRejected => _text(
    'trackingService.rejected',
    'The service could not accept this request. Check the values and try again.',
  );
  String get trackerInvalidResponse => _text(
    'trackingService.invalidResponse',
    'The service returned an unexpected response. Review your list before retrying.',
  );
  String get trackerUnreadable => _text(
    'trackingService.unreadable',
    'Could not read the saved account. Retry before disconnecting to keep your book links.',
  );
  String get trackerStorage => _text(
    'trackingService.storage',
    'Private storage is unavailable. Unlock your device and try again.',
  );
  String get trackerStale => _text(
    'trackingService.stale',
    'This action has expired. Reopen tracking to continue.',
  );
  String get trackerConflict => _text(
    'trackingService.conflict',
    'The entry changed. Refresh it and review the latest details before sending.',
  );
  String get trackerPending =>
      _text('trackingService.pending', 'Waiting for your browser…');
  String get trackerCallback => _text(
    'trackingService.callback',
    'Return to NextReader to finish connecting your reading list.',
  );
  String get trackerLoadFailed =>
      _text('trackingService.loadFailed', 'Unable to open tracking');
  String get trackerConnectAccount =>
      _text('trackingService.connectAccount', 'Connect an account');
  String trackerFind(String host) => _text(
    'trackingService.find',
    'Find this book on {0}',
    ['\u2068$host\u2069'],
  );
  String get trackerLocally =>
      _text('trackingService.locally', 'Linked locally');
  String trackerAutoStatus(String status) =>
      _text('trackingService.autoStatus', '{0} · Auto', [status]);
  String trackerReading(String status, int chapter) => _text(
    'trackingService.reading',
    '{0} · Chapter {1}',
    [status, formatNumber(chapter)],
  );
  String trackerReadingScore(String status, int chapter, int rating) => _text(
    'trackingService.readingScore',
    '{0} · Chapter {1} · {2}/10',
    [status, formatNumber(chapter), formatNumber(rating)],
  );
  String get trackerSummary => _text(
    'trackingService.summary',
    'Connect a reading list, then link a title from its book page. You decide which books share progress.',
  );
  String get trackerBookSummary => _text(
    'trackingService.bookSummary',
    'Search shares your query with one service. Linking checks its current entry. Updates are manual until you enable them.',
  );
  String get trackerPrivacy => _text(
    'trackingService.privacy',
    'Your library stores tokens and book links in encrypted storage. Tracking never sends chapter text.',
  );
  String trackerConnect(String provider) =>
      _text('trackingService.connect', 'Connect {0}', [provider]);
  String get trackerUseCustom => _text(
    'trackingService.useCustom',
    'Use a trusted MyNovelList v1 server. Enter the HTTPS origin without a path.',
  );
  String trackerVerifyToken(String provider, String host) => _text(
    'trackingService.verifyToken',
    'Use a token issued by {0}. Connecting sends it to {1} to verify the account.',
    [provider, '\u2068$host\u2069'],
  );
  String get trackerSessionToken =>
      _text('trackingService.sessionToken', 'Session token');
  String get trackerHttpsServer =>
      _text('trackingService.httpsServer', 'HTTPS server');
  String get trackerTrustTitle =>
      _text('trackingService.trustTitle', 'Trust this server?');
  String trackerTrustBody(String origin) => _text(
    'trackingService.trustBody',
    'Only continue if you control or trust {0}. It will receive your API token, searches and any updates you send.',
    ['\u2068$origin\u2069'],
  );
  String get trackerTrustConnect =>
      _text('trackingService.trustConnect', 'Trust and connect');
  String get trackerKitsuSignIn => _text(
    'trackingService.kitsuSignIn',
    'Sign in with Kitsu email & password',
  );
  String trackerKitsuHint(String host) => _text(
    'trackingService.kitsuHint',
    'NextReader sends these credentials to {0} to obtain a token. Your password is never saved.',
    ['\u2068$host\u2069'],
  );
  String get trackerKitsuUsername =>
      _text('trackingService.kitsuUsername', 'Kitsu email or username');
  String get trackerKitsuPassword =>
      _text('trackingService.kitsuPassword', 'Kitsu password');
  String get trackerKitsuConnect =>
      _text('trackingService.kitsuConnect', 'Sign in to Kitsu');
  String get trackerBrowser =>
      _text('trackingService.browser', 'Sign in with your browser');
  String get trackerRegister => _text(
    'trackingService.register',
    'Register a public client and use this exact redirect address. Keep client secrets private.',
  );
  String get trackerDeveloperSettings =>
      _text('trackingService.developerSettings', 'Open developer settings');
  String get trackerClientId =>
      _text('trackingService.clientId', 'Public client ID');
  String get trackerAniListHint => _text(
    'trackingService.aniListHint',
    'After approval, paste the displayed token below or exchange an authorization code.',
  );
  String get trackerMyAnimeListHint => _text(
    'trackingService.myAnimeListHint',
    'NextReader waits two minutes for approval. Use a browser on the device running NextReader.',
  );
  String trackerOpen(String provider) =>
      _text('trackingService.open', 'Open {0}', [provider]);
  String get trackerSecret =>
      _text('trackingService.secret', 'Client secret (for auth-code flow)');
  String get trackerCode => _text('trackingService.code', 'Authorization code');
  String get trackerExchange =>
      _text('trackingService.exchange', 'Exchange AniList code');
  String get trackerRefreshExisting =>
      _text('trackingService.refreshExisting', 'Refresh existing OAuth token');
  String get trackerMalClient =>
      _text('trackingService.malClient', 'MAL client ID');
  String trackerRefresh(String provider) =>
      _text('trackingService.refresh', 'Refresh {0} token', [provider]);
  String get trackerRefreshConnected =>
      _text('trackingService.refreshConnected', 'Refresh OAuth token');
  String get trackerUpdateToken =>
      _text('trackingService.updateToken', 'Update access token');
  String trackerDisconnect(String provider) =>
      _text('trackingService.disconnect', 'Disconnect {0}?', [provider]);
  String get trackerDisconnectUnknown => _text(
    'trackingService.disconnectUnknown',
    'This removes the entire local record for this provider, including its token and any book links. Your online list stays intact.',
  );
  String get trackerDisconnectDetail => _text(
    'trackingService.disconnectDetail',
    'This removes the token and local book links. Your online list stays intact. Revoke access on the service to invalidate the token.',
  );
  String trackerConnectedAs(String name) => _text(
    'trackingService.connectedAs',
    'Connected as {0}. Open a book and choose Tracking to manage its link and automatic updates.',
    ['\u2068$name\u2069'],
  );
  String get trackerLinkPrompt =>
      _text('trackingService.linkPrompt', 'Link this title?');
  String trackerLinkHint(String title, String host) => _text(
    'trackingService.linkHint',
    'Check “{0}” on {1} and save its link locally. Your online list stays intact.',
    ['\u2068$title\u2069', '\u2068$host\u2069'],
  );
  String get trackerLink => _text('trackingService.link', 'Link title');
  String trackerSearchHint(String host) => _text(
    'trackingService.searchHint',
    'Search sends only the text below to {0}.',
    ['\u2068$host\u2069'],
  );
  String get trackerNoMatches =>
      _text('trackingService.noMatches', 'No matches. Try a shorter title.');
  String get trackerMoveBack =>
      _text('trackingService.moveBack', 'Move progress back?');
  String get trackerSendPrompt =>
      _text('trackingService.sendPrompt', 'Send this update?');
  String get trackerSend => _text('trackingService.send', 'Send');
  String get trackerAutomaticPrompt =>
      _text('trackingService.automaticPrompt', 'Send progress automatically?');
  String trackerAutomaticHint(String host) => _text(
    'trackingService.automaticHint',
    'After each completed chapter, update this book on {0} while you are reading or rereading it. Incognito reading is excluded.',
    ['\u2068$host\u2069'],
  );
  String get trackerUnlinkPrompt =>
      _text('trackingService.unlinkPrompt', 'Unlink this book?');
  String get trackerUnlinkHint => _text(
    'trackingService.unlinkHint',
    'Remove the local link and stop updates. Your online entry stays intact.',
  );
  String get trackerUnlink => _text('trackingService.unlink', 'Unlink');
  String trackerMissingEntry(String host) => _text(
    'trackingService.missingEntry',
    'No entry yet on {0}. Sending will create it.',
    ['\u2068$host\u2069'],
  );
  String trackerLocalProgress(int chapter, int total) => _text(
    'trackingService.localProgress',
    '{0} of {1} completed locally',
    [formatNumber(chapter), formatNumber(total)],
  );
  String get trackerScore => _text('trackingService.score', 'Score');
  String get trackerNoChange => _text('trackingService.noChange', 'No change');
  String get trackerSendUpdate =>
      _text('trackingService.sendUpdate', 'Send update');
  String get trackerAutomatic =>
      _text('trackingService.automatic', 'Automatic updates');
  String get trackerRefreshEntry =>
      _text('trackingService.refreshEntry', 'Refresh entry');
  String get trackerUnlinkBook =>
      _text('trackingService.unlinkBook', 'Unlink book');
  String trackerLinked(int count) => _plural(
    'trackingService.linked',
    count,
    const {'one': '{0} linked book', 'other': '{0} linked books'},
  );
  String trackerChapters(int count) => _plural(
    'trackingService.chapters',
    count,
    const {'one': '{0} chapter', 'other': '{0} chapters'},
  );
  String trackerRating(int score) =>
      _text('trackingService.rating', '{0} / 10', [formatNumber(score)]);
  String trackerAccount(String name, String summary) => _text(
    'trackingService.account',
    '{0} · {1}',
    ['\u2068$name\u2069', summary],
  );
  String trackerResult(String chapters, String id) => _text(
    'trackingService.result',
    '{0} · #{1}',
    [chapters, '\u2068$id\u2069'],
  );
  String trackerResultId(String id) =>
      _text('trackingService.resultId', '#{0}', ['\u2068$id\u2069']);
}
