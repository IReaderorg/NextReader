part of 'app_strings.dart';

extension CloudSyncStrings on AppStrings {
  String get cloudLegacyLink => _text(
    'cloudSync.legacyLink',
    'This sign-in link is no longer supported. Start again in Sync & Cloud Backup.',
  );
  String get cloudLinkTitle =>
      _text('cloudSync.linkTitle', 'OS Deep Links (nextreader://)');
  String get cloudLinkHint => _text(
    'cloudSync.linkHint',
    'Try nextreader://book/1, nextreader://reader/1/0, nextreader://settings or nextreader://community. To add a repository, use nextreader://source/add?repo=<https>.',
  );
  String get cloudLinkInput =>
      _text('cloudSync.linkInput', 'Test deep link URI');
  String get cloudDispatch => _text('cloudSync.dispatch', 'Dispatch');
  String get cloudLinkInvalid =>
      _text('cloudSync.linkInvalid', 'Enter a valid Omnira link.');
  String cloudLinkBook(int value0) =>
      _text('cloudSync.linkBook', 'Open book #{0}', [formatNumber(value0)]);
  String cloudLinkReader(int value0, int value1) => _text(
    'cloudSync.linkReader',
    'Open book #{0} · Chapter {1}',
    [formatNumber(value0), formatNumber(value1)],
  );
  String cloudLinkRepo(String value0) =>
      _text('cloudSync.linkRepo', 'Add repository from {0}', [value0]);
  String get cloudTitle => _text('cloudSync.title', 'Sync & Cloud Backup');
  String get cloudSettingsHint => _text(
    'cloudSync.settingsHint',
    'Supabase, Google Drive and local backups',
  );
  String get cloudWifiHint => _text(
    'cloudSync.wifiHint',
    'Use Omnira on trusted devices over your local network',
  );
  String get cloudWifi => _text('cloudSync.wifi', 'WiFi Sync');
  String get cloudNetworkTitle =>
      _text('cloudSync.networkTitle', 'WiFi / Local Network Sync');
  String get cloudEnableLan =>
      _text('cloudSync.enableLan', 'Enable LAN WiFi access');
  String get cloudLanHint => _text(
    'cloudSync.lanHint',
    'Set up server and device certificates using docs/web-server.md. Run the command on your computer to start sharing. Stop the server to end access.',
  );
  String get cloudPort => _text('cloudSync.port', 'Server port');
  String get cloudSavePort => _text('cloudSync.savePort', 'Save port');
  String get cloudPortRange =>
      _text('cloudSync.portRange', 'Choose a port between 1024 and 65535.');
  String cloudCopyCommand(String value0) => _text(
    'cloudSync.copyCommand',
    'Copy LAN command (0.0.0.0:{0})',
    [value0],
  );
  String get cloudConfigured =>
      _text('cloudSync.configured', 'Your Supabase project is configured.');
  String get cloudProjectHint => _text(
    'cloudSync.projectHint',
    'Connect your Supabase project to sync across devices.',
  );
  String get cloudProjectUrl =>
      _text('cloudSync.projectUrl', 'Supabase project URL');
  String get cloudAnonKey => _text('cloudSync.anonKey', 'Supabase anon key');
  String get cloudShowKey => _text('cloudSync.showKey', 'Show key');
  String get cloudHideKey => _text('cloudSync.hideKey', 'Hide key');
  String get cloudSaveProject =>
      _text('cloudSync.saveProject', 'Save Supabase');
  String get cloudImportConfig =>
      _text('cloudSync.importConfig', 'Import config');
  String get cloudExportConfig =>
      _text('cloudSync.exportConfig', 'Export JSON');
  String get cloudCopyConfig => _text(
    'cloudSync.copyConfig',
    'Copy the project URLs and public keys to the clipboard?',
  );
  String get cloudImportHint => _text(
    'cloudSync.importHint',
    'Paste IReader JSON or properties for a single project or multiple projects.',
  );
  String get cloudConfigInput =>
      _text('cloudSync.configInput', 'JSON or properties');
  String get cloudConfigError => _text(
    'cloudSync.configError',
    'Check the Supabase project URL and public key.',
  );
  String get cloudClearProject => _text(
    'cloudSync.clearProject',
    'Clear all saved Supabase projects on this device?',
  );
  String get cloudSettingsSaved =>
      _text('cloudSync.settingsSaved', 'Settings saved.');
  String get cloudLocalTitle => _text('cloudSync.localTitle', 'Local backups');
  String get cloudManualBackup => _text(
    'cloudSync.manualBackup',
    'Omnira does not create or delete local backups automatically.',
  );
  String get cloudManualCovers => _text(
    'cloudSync.manualCovers',
    'Save copies of stored images in manual .nrb files. Cover links stay in the archive either way. Google Drive backups always include saved book covers.',
  );
  String get cloudBackupLocation => _text(
    'cloudSync.backupLocation',
    'Open {0} in {1} to save or restore a file.',
    [backupAndRestore, settings],
  );
  String get cloudSchedule =>
      _text('cloudSync.schedule', 'Scheduled local backups');
  String get cloudScheduleHint => _text(
    'cloudSync.scheduleHint',
    'Save unencrypted .nrb files in Download/NextReader Backups on this device. The schedule stops at your limit and never deletes backups.',
  );
  String get cloudScheduleConsent => _text(
    'cloudSync.scheduleConsent',
    'The first copy can start now. Backups include offline chapters, reading history, notes and future books. Other people or apps with access to Downloads may read or sync them. Android may delay backups. Turning on app lock, approving a restore or updating Omnira stops this schedule.',
  );
  String get cloudScheduleLocked => _text(
    'cloudSync.scheduleLocked',
    'Scheduled backups are unavailable with app lock. You can still save a manual backup.',
  );
  String get cloudScheduleError => _text(
    'cloudSync.scheduleError',
    'Could not confirm the backup schedule. Refresh to check its status.',
  );
  String get cloudScheduleStart =>
      _text('cloudSync.scheduleStart', 'Start backups');
  String get cloudScheduleStop =>
      _text('cloudSync.scheduleStop', 'Stop scheduled backups');
  String get cloudScheduleHours =>
      _text('cloudSync.scheduleHours', 'Interval in hours');
  String get cloudScheduleMaximum =>
      _text('cloudSync.scheduleMaximum', 'Maximum new backups');
  String cloudScheduleProgress(int saved, int limit, int hours) => _text(
    'cloudSync.scheduleProgress',
    'Saved {0} of {1} · Interval {2} h',
    [formatNumber(saved), formatNumber(limit), formatNumber(hours)],
  );
  String get cloudScheduleCovers => _text(
    'cloudSync.scheduleCovers',
    'Scheduled copies include saved covers.',
  );
  String get cloudScheduleNoCovers => _text(
    'cloudSync.scheduleNoCovers',
    'Scheduled copies omit stored cover images.',
  );
  String get cloudScheduleFull => _text(
    'cloudSync.scheduleFull',
    'Limit reached. The schedule has stopped. Review your files before starting again.',
  );
  String get cloudScheduleInterrupted => _text(
    'cloudSync.scheduleInterrupted',
    'The schedule needs review. Check your files, stop the schedule, then start again.',
  );
  String get cloudThreeDays => _text('cloudSync.threeDays', 'Every 3 days');
  String get cloudCovers => _text('cloudSync.covers', 'Include book covers');
  String get cloudQueueTitle =>
      _text('cloudSync.queueTitle', 'Remote Sync Queue & Conflicts');
  String get cloudPolicy =>
      _text('cloudSync.policy', 'Conflict resolution policy');
  String get cloudLocal => _text('cloudSync.local', 'Keep local');
  String get cloudRemoteChoice =>
      _text('cloudSync.remoteChoice', 'Keep remote');
  String get cloudLatest => _text('cloudSync.latest', 'Merge latest');
  String cloudQueueTotals(int value0, int value1) => _text(
    'cloudSync.queueTotals',
    '{0} queued · Conflicts {1}',
    [formatNumber(value0), formatNumber(value1)],
  );
  String get cloudEnqueue => _text('cloudSync.enqueue', 'Queue snapshot');
  String get cloudEnqueueHint => _text(
    'cloudSync.enqueueHint',
    'Queue saved reading positions on this device. Choose Sync Now to send them.',
  );
  String get cloudSyncLibrary => _text('cloudSync.syncLibrary', 'Sync library');
  String cloudQueueConsent(String value0) => _text(
    'cloudSync.queueConsent',
    'Sync reading positions with {0}? This sends book and chapter identifiers, positions and reading times. Incoming changes may update your progress.',
    [value0],
  );
  String cloudLibraryConsent(String value0) => _text(
    'cloudSync.libraryConsent',
    'Send your library to {0}? This includes book identifiers, titles, authors, favorites, last read times and local Omnira links. Chapter text and covers stay on this device.',
    [value0],
  );
  String get cloudManifest => _text(
    'cloudSync.manifest',
    'Also create a one-time IReader snapshot of these book details and identifiers. Existing snapshots are never replaced.',
  );
  String cloudPosition(int value0, int value1) => _text(
    'cloudSync.position',
    'Chapter {0} · {1}%',
    [formatNumber(value0), formatNumber(value1)],
  );
  String cloudSummary(int value0, int value1, int value2) => _text(
    'cloudSync.summary',
    'Sent {0} · Received {1} · Failed {2}',
    [formatNumber(value0), formatNumber(value1), formatNumber(value2)],
  );
  String cloudLibrarySummary(int value0, int value1) => _text(
    'cloudSync.librarySummary',
    'Books sent {0} · Failed {1}',
    [formatNumber(value0), formatNumber(value1)],
  );
  String cloudLastSync(String value0) =>
      _text('cloudSync.lastSync', 'Last sync {0}', [value0]);
  String cloudAttempts(int value0, String value1) => _text(
    'cloudSync.attempts',
    'Attempts {0} · {1}',
    [formatNumber(value0), value1],
  );
  String get cloudSnapshot => _text('cloudSync.snapshot', 'Library snapshot');
  String cloudSnapshotCount(int value0) => _text(
    'cloudSync.snapshotCount',
    'Books in snapshot {0}',
    [formatNumber(value0)],
  );
  String get cloudLegacyBook =>
      _text('cloudSync.legacyBook', 'Saved reading progress');
  String get cloudLegacyConflict => _text(
    'cloudSync.legacyConflict',
    'This older record has no reading position. Your choice only dismisses the conflict.',
  );
  String cloudLocalPosition(String value0) =>
      _text('cloudSync.localPosition', 'On this device · {0}', [value0]);
  String cloudRemotePosition(String value0) =>
      _text('cloudSync.remotePosition', 'On the server · {0}', [value0]);
  String get cloudLocalChosen =>
      _text('cloudSync.localChosen', 'Local version kept.');
  String get cloudRemoteChosen =>
      _text('cloudSync.remoteChosen', 'Remote version kept.');
  String get cloudConflictNote => _text(
    'cloudSync.conflictNote',
    'Keeping local queues this position for the next sync. Keeping remote updates your position now.',
  );
  String get cloudDriveTitle =>
      _text('cloudSync.driveTitle', 'Cloud OAuth (Google Drive & Trackers)');
  String get cloudDriveHint => _text(
    'cloudSync.driveHint',
    'Use your Google desktop OAuth client ID to connect the private app folder in Drive.',
  );
  String get cloudTokenHint => _text(
    'cloudSync.tokenHint',
    'Connect with a Google Drive access token for the private app folder.',
  );
  String get cloudDriveConnected =>
      _text('cloudSync.driveConnected', 'Google Drive connected');
  String get cloudClientId =>
      _text('cloudSync.clientId', 'Google OAuth client ID');
  String get cloudSaveClient => _text('cloudSync.saveClient', 'Save client ID');
  String get cloudStart => _text('cloudSync.start', 'Sign in with Google');
  String get cloudReply => _text(
    'cloudSync.reply',
    'Return to Omnira to finish connecting your account.',
  );
  String get cloudFinish => _text('cloudSync.finish', 'Finish connecting');
  String get cloudFinishHint => _text(
    'cloudSync.finishHint',
    'Finish signing in on this computer, then continue. If the browser did not return, paste the full callback URL or authorization code.',
  );
  String get cloudCopyUrl => _text('cloudSync.copyUrl', 'Copy sign-in link');
  String get cloudBrowserFailed => _text(
    'cloudSync.browserFailed',
    'Could not open the browser. Copy the sign-in link and open it on this computer.',
  );
  String get cloudCallback =>
      _text('cloudSync.callback', 'Callback URL or code (optional)');
  String get cloudSecret =>
      _text('cloudSync.secret', 'Client secret (optional)');
  String get cloudUseToken =>
      _text('cloudSync.useToken', 'Use an access token');
  String get cloudAccessToken => _text('cloudSync.accessToken', 'Access token');
  String get cloudRefreshInput =>
      _text('cloudSync.refreshInput', 'Refresh token (optional)');
  String get cloudRefreshToken =>
      _text('cloudSync.refreshToken', 'Refresh token');
  String get cloudForgetDrive => _text(
    'cloudSync.forgetDrive',
    'Disconnect Google Drive and remove the saved credentials from this device?',
  );
  String get cloudTracker => _text('cloudSync.tracker', 'Tracker OAuth');
  String get cloudBackups =>
      _text('cloudSync.backups', 'Google Drive backups (.nrb)');
  String get cloudUploadBackup =>
      _text('cloudSync.uploadBackup', 'Upload .nrb backup');
  String get cloudUpload => _text('cloudSync.upload', 'Upload');
  String get cloudUploadConsent => _text(
    'cloudSync.uploadConsent',
    'Upload a library backup to Google Drive? It may contain offline chapters, notes, reading history and personal settings.',
  );
  String cloudUploaded(String value0) =>
      _text('cloudSync.uploaded', 'Uploaded {0} to Google Drive.', [value0]);
  String get cloudList => _text('cloudSync.list', 'List Drive backups');
  String get cloudNoBackups =>
      _text('cloudSync.noBackups', 'No .nrb backups found in Google Drive.');
  String cloudDeleteBackup(String value0) => _text(
    'cloudSync.deleteBackup',
    'Delete {0} from Google Drive?',
    [value0],
  );
  String cloudTransfer(int value0) => _text(
    'cloudSync.transfer',
    'Bytes transferred {0}',
    [formatNumber(value0)],
  );
  String cloudTransferOf(int value0, int value1) => _text(
    'cloudSync.transferOf',
    'Transferred {0} of {1} bytes',
    [formatNumber(value0), formatNumber(value1)],
  );
  String get cloudDevices => _text('cloudSync.devices', 'Trusted Devices');
  String get cloudThisDevice => _text('cloudSync.thisDevice', 'This device');
  String cloudCurrentName(String value0) =>
      _text('cloudSync.currentName', '{0} (this device)', [value0]);
  String get cloudCompanion => _text('cloudSync.companion', 'Companion');
  String cloudTrusted(String value0, String value1) =>
      _text('cloudSync.trusted', '{0} · #{1} · Trusted', [value0, value1]);
  String cloudRevoked(String value0, String value1) =>
      _text('cloudSync.revoked', '{0} · #{1} · Revoked', [value0, value1]);
  String get cloudAddDevice =>
      _text('cloudSync.addDevice', 'Register companion device');
  String get cloudDeviceName => _text('cloudSync.deviceName', 'Device name');
  String get cloudPlatform => _text('cloudSync.platform', 'Platform');
  String get cloudRename => _text('cloudSync.rename', 'Rename device');
  String cloudRevoke(String value0) => _text(
    'cloudSync.revoke',
    'Revoke trust for {0} on this device?',
    [value0],
  );
  String get cloudInvalid =>
      _text('cloudSync.invalid', 'Check the values and try again.');
  String get cloudEmpty => _text(
    'cloudSync.empty',
    'Read an offline chapter to save a position before queuing a snapshot.',
  );
  String get cloudLimit => _text(
    'cloudSync.limit',
    'The request exceeds the supported size. Try a smaller selection.',
  );
  String get cloudStale => _text(
    'cloudSync.stale',
    'Sync data changed elsewhere. Review the latest values and try again.',
  );
  String get cloudStorage => _text(
    'cloudSync.storage',
    'Could not access local sync data. Check your storage and try again.',
  );
  String get cloudAccount => _text(
    'cloudSync.account',
    'Sign out and sign in again to connect to the selected Supabase project.',
  );
  String get cloudNetwork =>
      _text('cloudSync.network', 'Check the connection and try again.');
  String get cloudRejected => _text(
    'cloudSync.rejected',
    'The server rejected the request. Check your account permissions.',
  );
  String get cloudRemote =>
      _text('cloudSync.remote', 'The server returned an unexpected response.');
  String get cloudDevice =>
      _text('cloudSync.device', 'Check the device name and platform.');
  String get cloudCurrentDevice =>
      _text('cloudSync.currentDevice', 'You cannot revoke this device.');
  String get cloudBusy => _text(
    'cloudSync.busy',
    'A sync operation is in progress. Try again shortly.',
  );
  String get cloudAuthorization => _text(
    'cloudSync.authorization',
    'Connect Google Drive again to authorize access.',
  );
  String get cloudExpired =>
      _text('cloudSync.expired', 'Sign-in expired. Start again.');
  String get cloudDenied =>
      _text('cloudSync.denied', 'Google Drive access was denied.');
  String get cloudBadCallback => _text(
    'cloudSync.badCallback',
    'Check the return URL or code for this sign-in attempt.',
  );
  String get cloudPending => _text(
    'cloudSync.pending',
    'Complete sign-in in your browser, then try again.',
  );
  String get cloudDriveUpgrade => _text(
    'cloudSync.driveUpgrade',
    'Update the Omnira server before uploading a backup to Google Drive.',
  );
  String get cloudUnavailable => _text(
    'cloudSync.unavailable',
    'Google Drive is unavailable here. Check the app and server settings.',
  );
  String get cloudChapterUnavailable => _text(
    'cloudSync.chapterUnavailable',
    'Download the matching chapter, then try again.',
  );
  String get cloudPreview => _text(
    'cloudSync.preview',
    'This preview is no longer valid. Download the backup again to review it.',
  );
  String get cloudDisconnectFirst => _text(
    'cloudSync.disconnectFirst',
    'Disconnect Google Drive before changing the client ID.',
  );
  String get cloudUnknown => _text(
    'cloudSync.unknown',
    'Could not complete the operation. Try again.',
  );
  String get cloudReset => _text('cloudSync.reset', 'Reset sync queue');
  String get cloudRequeue => _text(
    'cloudSync.requeue',
    'These changes cannot be sent with this account. Queue a new snapshot to replace them with your current reading positions.',
  );
  String get cloudResetConsent => _text(
    'cloudSync.resetConsent',
    'Clear queued changes, conflicts and sync history on this device and restore the default conflict policy? Your books, trusted devices and sign-in will stay unchanged.',
  );
  String cloudStamp(String date, String time) =>
      _text('cloudSync.stamp', '{0} · {1}', [date, time]);
}
