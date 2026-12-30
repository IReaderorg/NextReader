part of 'app_strings.dart';

extension VideoStrings on AppStrings {
  String get videoPlayer => _text('video.player', 'Video player');
  String get videoRotatePortrait =>
      _text('video.rotatePortrait', 'Switch to portrait');
  String get videoRotateLandscape =>
      _text('video.rotateLandscape', 'Switch to landscape');
  String get videoRotationSaveFailed => _text(
    'video.rotationSaveFailed',
    'Could not save the video orientation. Try again.',
  );
  String get videoLocal => _text('video.local', 'Play videos from this device');
  String get videoPrivate => _text(
    'video.private',
    'Choose one video or several for a playlist. Your files stay on this device.',
  );
  String get videoOpen => _text('video.open', 'Choose videos');
  String get videoPrevious => _text('video.previous', 'Previous video');
  String get videoNext => _text('video.next', 'Next video');
  String get videoPlaylist => _text('video.playlist', 'Playlist');
  String get videoCaptions => _text('video.captions', 'Subtitles');
  String get videoAutoCaptions =>
      _text('video.autoCaptions', 'Automatic subtitles for new videos');
  String get videoCaptionFile =>
      _text('video.captionFile', 'Choose subtitle file');
  String get videoCaptionError => _text(
    'video.captionError',
    'Choose a valid UTF-8 subtitle file up to 2 MB.',
  );
  String get videoForward => _text('video.forward', 'Forward 10 seconds');
  String get videoRewind => _text('video.rewind', 'Back 10 seconds');
  String get videoNotPlayable => _text(
    'video.notPlayable',
    'This video could not be played. Try a different file or quality.',
  );
  String get videoUnsupported => _text(
    'video.unsupported',
    'Video playback is unavailable on this device.',
  );
  String get videoExpired => _text(
    'video.expired',
    'This selection has expired. Refresh the list and choose again.',
  );
  String get videoPermission => _text(
    'video.permission',
    'The source no longer has permission to play this video.',
  );
  String get videoBusy =>
      _text('video.busy', 'Close another player and try again.');
  String get videoUnavailable =>
      _text('video.unavailable', 'Could not open this video. Try again.');
  String get videoNoStream =>
      _text('video.noStream', 'No stream available for this title.');
  String get videoWatch => _text('video.watch', 'Watch video');
  String get videoEpisodes => _text('video.episodes', 'Episodes');
  String videoEpisode(String v0) => _text('video.episode', 'Episode {0}', [v0]);
  String videoSeason(String v0) => _text('video.season', 'Season {0}', [v0]);
  String videoSeasonEpisode(String v0, String v1) =>
      _text('video.seasonEpisode', 'Season {0} · Episode {1}', [v0, v1]);
  String get videoQuality => _text('video.quality', 'Video quality');
  String videoConsent(String v0) => _text(
    'video.consent',
    'Stream media and optional subtitles from {0}? This site will receive your IP address.',
    [v0],
  );
  String get videoNoEpisodes => _text(
    'video.noEpisodes',
    'No playable videos are available for this title.',
  );
  String videoSubtitleList(String v0) =>
      _text('video.subtitleList', 'Subtitles · {0}', [v0]);
  String get videoLocked => _text(
    'video.locked',
    'Playback stopped when the app locked. Choose the video again to resume.',
  );
  String get videoExpand => _text('video.expand', 'Hide the app bar');
  String get videoCollapse => _text('video.collapse', 'Show the app bar');
  String get videoTooMany =>
      _text('video.tooMany', 'Choose up to 256 videos at once.');
  String get videoLocalTrack => _text('video.localTrack', 'Local subtitles');
  String get videoOriginalTrack =>
      _text('video.originalTrack', 'Original subtitles');
  String videoLanguageTrack(String v0) =>
      _text('video.languageTrack', 'Translated · {0}', [v0]);
  String videoTranslateProgress(String v0) =>
      _text('video.translateProgress', 'Translating subtitles · {0}%', [v0]);
  String get videoTranslateFailed => _text(
    'video.translateFailed',
    'Subtitle translation stopped. You can try again or keep the original subtitles.',
  );
  String get videoFileTypes =>
      _text('video.fileTypes', 'SRT, WebVTT, ASS, SSA · UTF-8 · 2 MB max');
  String get videoPickFirst =>
      _text('video.pickFirst', 'Select subtitles to translate.');
  String get videoOriginalAndTranslated =>
      _text('video.originalAndTranslated', 'Show both languages');
  String get videoLoadTrackFailure => _text(
    'video.loadTrackFailure',
    'Could not load subtitles. Try another track or choose a file.',
  );
  String get videoSubtitleDelay =>
      _text('video.subtitleDelay', 'Subtitle timing');
  String videoDelayValue(String v0) =>
      _text('video.delayValue', '{0} ms', [v0]);
  String get videoChangeQuality =>
      _text('video.changeQuality', 'Change quality');
  String get videoTranscript => _text('video.transcript', 'Transcript');
  String get videoIntro => _text('video.intro', 'Intro');
  String get videoOutro => _text('video.outro', 'Credits');
  String get videoRecap => _text('video.recap', 'Recap');
  String get videoPreview => _text('video.preview', 'Preview');
  String get videoAd => _text('video.ad', 'Advertisement');
  String get videoHighlight => _text('video.highlight', 'Highlight');
  String get videoChapter => _text('video.chapter', 'Chapter');
  String get videoChapters => _text('video.chapters', 'Chapters');
  String get videoSkipSection => _text('video.skipSection', 'Skip section');
  String get videoAutomatic => _text('video.automatic', 'Auto');
  String get videoAudioTrack => _text('video.audioTrack', 'Audio track');
  String get videoServers => _text('video.servers', 'Playback options');
  String get videoLoadEpisodes => _text('video.loadEpisodes', 'Load episodes');
  String get videoEpisodeLookup => _text(
    'video.episodeLookup',
    'Review the sites this source will contact to load the episode list.',
  );
  String get videoEpisodeEmpty =>
      _text('video.episodeEmpty', 'No episodes are available for this title.');
  String videoEpisodeSites(String provider, List<String> origins) => _text(
    'video.episodeSites',
    'Allow {0} to load the episode list for this title? These sites can see your IP address and request.\n\n{1}\n\nYou’ll approve any later stream lookup and playback separately.',
    [
      '\u2066$provider\u2069',
      origins.map((site) => '\u2066$site\u2069').join('\n'),
    ],
  );
  String get videoPartial =>
      _text('video.partial', 'Some playback options aren’t available.');
  String get videoDevice => _text('video.device', 'Best fit for this device');
  String get videoReload => _text('video.reload', 'Refresh playback link');
  String get videoLive => _text('video.live', 'Live');
  String get videoEmbedded => _text('video.embedded', 'Embedded subtitles');
  String get videoEmbeddedHint => _text(
    'video.embeddedHint',
    'Only text cues available to the decoder can be translated.',
  );
  String get videoOffline => _text('video.offline', 'Offline media');
  String get videoSaveOffline => _text('video.saveOffline', 'Save offline');
  String get videoOfflineHint =>
      _text('video.offlineHint', 'Play saved videos and audio on this device.');
  String get videoOfflineEmpty => _text(
    'video.offlineEmpty',
    'Open a video or audio track that allows downloads to save it here.',
  );
  String videoOfflineConsent(String v0) => _text(
    'video.offlineConsent',
    'Download this selection from {0}? It will use device storage. Subtitles from other files are kept separately.',
    [v0],
  );
  String videoOfflineRemove(String v0) => _text(
    'video.offlineRemove',
    'Remove the saved media and any unfinished download for “{0}” from this device?',
    [v0],
  );
  String get videoOfflineResume => _text(
    'video.offlineResume',
    'Open the original track in the same quality to resume.',
  );
  String get videoOfflinePaused => _text('video.offlinePaused', 'Paused');
  String get videoOfflineLoading =>
      _text('video.offlineLoading', 'Downloading');
  String get videoOfflineBlocked => _text(
    'video.offlineBlocked',
    'Unlock the app and turn off incognito mode to use offline media.',
  );
  String get videoOfflineChanged => _text(
    'video.offlineChanged',
    'The file changed. Remove the partial download before starting again.',
  );
  String get videoOfflineUnsupported => _text(
    'video.offlineUnsupported',
    'This server doesn’t support safe resumable downloads for this track.',
  );
  String get videoOfflineLimit => _text(
    'video.offlineLimit',
    'There isn’t enough room for this download. Remove a saved file or choose a smaller track.',
  );
  String get videoOfflineFailed => _text(
    'video.offlineFailed',
    'Couldn’t save or read this file. Check storage and try again.',
  );
  String videoOfflineProgress(String v0, String v1) =>
      _text('video.offlineProgress', '{0} of {1} MiB', [v0, v1]);
  String get videoGuide => _text('video.guide', 'Programme guide');
  String get videoRadio => _text('video.radio', 'Radio');
  String get videoTelevision => _text('video.television', 'TV');
  String get videoUpcoming => _text('video.upcoming', 'Upcoming');
  String get videoEnded => _text('video.ended', 'Ended');
  String get videoReplay => _text('video.replay', 'Replay');
  String videoReplayUntil(String v0) =>
      _text('video.replayUntil', 'Replay until {0}', [v0]);
  String get videoNoSeek => _text('video.noSeek', 'Seeking unavailable');
  String get videoDestinations =>
      _text('video.destinations', 'Play on another device or app');
  String get videoExternal => _text('video.external', 'Open in another player');
  String get videoExternalWindows =>
      _text('video.externalWindows', 'Open in VLC');
  String get videoExternalHint => _text(
    'video.externalHint',
    'Share this track for up to 15 minutes. Keep this page open. Your subtitle and translation settings stay here.',
  );
  String get videoExternalError =>
      _text('video.externalError', 'No compatible player opened.');
  String get videoExternalWindowsError => _text(
    'video.externalWindowsError',
    'Could not open VLC. Install VLC in the standard Windows location and try again.',
  );
  String get videoCast => _text('video.cast', 'Cast to a DLNA device');
  String get videoCastAddress =>
      _text('video.castAddress', 'Device description URL');
  String get videoCastHint => _text(
    'video.castHint',
    'Enter your device’s HTTP address on this network, including the port and XML path. Only use a device you trust.',
  );
  String get videoCastConfirm => _text(
    'video.castConfirm',
    'Allow this device to play the selected track over your local network? Keep this page open. Access ends when you stop or after two hours.',
  );
  String get videoCastInvalid => _text(
    'video.castInvalid',
    'Enter a local IPv4 device address with a path ending in .xml.',
  );
  String get videoCastError => _text(
    'video.castError',
    'Could not reach this device. Check the address and whether it supports DLNA playback.',
  );
  String get videoStopSharing => _text('video.stopSharing', 'Stop sharing');
  String get videoRemoteControls =>
      _text('video.remoteControls', 'Playback controls');
  String get videoRemoteNotice =>
      _text('video.remoteNotice', 'This player is sharing the current track.');
  String get videoResumeHere =>
      _text('video.resumeHere', 'Return to this player');
  String get videoRenew => _text('video.renew', 'Refresh playback link');
  String get videoExpiresSoon => _text(
    'video.expiresSoon',
    'This link expires soon. Refresh to keep watching.',
  );
  String get videoNowPlaying => _text('video.nowPlaying', 'Now playing');
  String get videoDestinationLockHint => _text(
    'video.destinationLockHint',
    'Sharing stops if the app locks or you switch to private browsing.',
  );
  String get videoTryServers => _text('video.tryServers', 'Try servers');
  String videoServerReview(String servers) => _text(
    'video.serverReview',
    'Find streams on these servers for this selection? Each can see the title, episode details and your IP address. You choose what to play.\n\n{0}',
    [servers],
  );
  String videoServerProgress(int current, int total) => _text(
    'video.serverProgress',
    'Checking server {0} of {1}',
    [current, total],
  );
  String get videoReviewServer => _text(
    'video.reviewServer',
    'Select this server separately to review its access.',
  );
  String videoFallbackOrder(int position) =>
      _text('video.fallbackOrder', 'Backup {0}', [position]);
  String videoFallbackQueueHint(int limit) => _text(
    'video.fallbackQueueHint',
    'Choose up to {0} backups. Each is tried once, in the order you approve it.',
    [limit],
  );
  String videoFallbackLimit(int limit) => _text(
    'video.fallbackLimit',
    'Remove a backup to add another. The limit is {0}.',
    [limit],
  );
  String get videoPlayWithBackups =>
      _text('video.playWithBackups', 'Play with backups');
  String videoPlayOrderReview(String options) => _text(
    'video.playOrderReview',
    'Start with the first stream. If it fails, try the next one in this order. Each site you connect to can see your IP address.\n\n{0}',
    [options],
  );
  String get videoFallback => _text('video.fallback', 'Backup server');
  String get videoFallbackHint => _text(
    'video.fallbackHint',
    'Choose a backup stream to try once if this track fails.',
  );
  String videoFallbackConsent(String v0) => _text(
    'video.fallbackConsent',
    'If this track fails, allow this player to connect to {0} once?',
    [v0],
  );
  String get videoFallbackStarted =>
      _text('video.fallbackStarted', 'Switched to the approved backup stream.');
  String get videoAutoRefresh =>
      _text('video.autoRefresh', 'Refresh expiring links');
  String get videoAutoRefreshHint => _text(
    'video.autoRefreshHint',
    'Refresh this track automatically on the same host during playback.',
  );
  String get videoStopFallback =>
      _text('video.stopFallback', 'Remove backup server');
  String get videoDestinationEnded => _text(
    'video.destinationEnded',
    'Sharing has ended. You can try another player or return here.',
  );
  String get videoResolve => _text('video.resolve', 'Find streams');
  String videoResolveSites(String v0, String v1) => _text(
    'video.resolveSites',
    'Allow {0} to look up this selection on these websites? They can see your network address and request. Playback requires separate approval.\n\n{1}',
    [v0, v1],
  );
  String get videoStoryboard => _text('video.storyboard', 'Frame preview');
  String get videoSeekHere => _text('video.seekHere', 'Seek here');
  String get videoPreviewUnavailable =>
      _text('video.previewUnavailable', 'This preview is unavailable.');
  String get videoLoadPreview => _text('video.loadPreview', 'Load preview');
  String get videoPreviewPosition =>
      _text('video.previewPosition', 'Preview position');
  String get videoHistoryClear =>
      _text('video.historyClear', 'Clear playback positions');
  String get videoHistoryExplain => _text(
    'video.historyExplain',
    'Start all episodes from the beginning next time. Your downloads and reading progress will stay intact.',
  );
  String get videoHistoryCleared =>
      _text('video.historyCleared', 'Playback positions cleared.');
  String get videoHistoryIssue =>
      _text('video.historyIssue', 'Playback positions are unavailable.');
  String videoSearchProvider(String domain) =>
      _text('video.searchProvider', 'Search {0}', [domain]);
  String videoSearchConsent(String sites) => _text(
    'video.searchConsent',
    'Search for subtitles and load a matching preferred language? The service receives the title ID and episode number. These sites may receive your IP address.\n\n{0}',
    [sites],
  );
  String get videoOtherCaptions =>
      _text('video.otherCaptions', 'Other subtitles');
  String videoCaptionConsent(String v0, String v1) => _text(
    'video.captionConsent',
    'Load “{0}” from the following sites? They will receive your IP address.\n\n{1}',
    [v0, v1],
  );
  String videoTranslatePartial(String v0) => _text(
    'video.translatePartial',
    'Translation stopped at {0}%. Finished lines are still visible. Retry with the same settings to resume.',
    [v0],
  );
  String get videoTranslateLimit => _text(
    'video.translateLimit',
    'This translation reached the memory limit. The remaining lines use the original subtitles.',
  );
  String get videoFollowCue => _text('video.followCue', 'Follow current line');
  String get videoJumpToCue => _text('video.jumpToCue', 'Jump to current line');
  String get videoShowMarkers => _text('video.showMarkers', 'Show chapters');
  String get videoAllSeasons => _text('video.allSeasons', 'All seasons');
  String get videoFindEpisode =>
      _text('video.findEpisode', 'Episode title or number');
  String get videoFindProgramme =>
      _text('video.findProgramme', 'Programme or channel');
  String get offlineMediaSearch =>
      _text('video.offlineMediaSearch', 'Search saved media');
  String get offlineMediaNoMatch =>
      _text('video.offlineMediaNoMatch', 'No matching saved media');
  String get offlineMediaVideo => _text('video.offlineMediaVideo', 'Video');
  String get offlineMediaAudio => _text('video.offlineMediaAudio', 'Audio');
  String get offlineMediaUnfinished =>
      _text('video.offlineMediaUnfinished', 'Unfinished');
  String get offlineMediaFailed =>
      _text('video.offlineMediaFailed', 'Download failed');
  String get offlineMediaLocalTrack =>
      _text('video.offlineMediaLocalTrack', 'Saved on this device');
  String get offlineMediaFormat => _text('video.offlineMediaFormat', 'Format');
  String offlineMediaResumeAt(String v0) =>
      _text('video.offlineMediaResumeAt', 'Resume at {0}', [v0]);
  String get offlineMediaBusy => _text(
    'video.offlineMediaBusy',
    'This media file is busy. Try again shortly.',
  );
  String get offlineMediaHistoryPrompt => _text(
    'video.offlineMediaHistoryPrompt',
    'Retry to load your saved position, or play from the beginning without changing it.',
  );
  String get personalCaptionsTitle =>
      _text('video.personalCaptionsTitle', 'My subtitle file');
  String get personalCaptionsHint => _text(
    'video.personalCaptionsHint',
    'Pick a file to keep its subtitles and timing with this download.',
  );
  String get personalCaptionsRestore =>
      _text('video.personalCaptionsRestore', 'Use saved file');
  String get personalCaptionsSave =>
      _text('video.personalCaptionsSave', 'Save subtitle file');
  String get personalCaptionsReplace =>
      _text('video.personalCaptionsReplace', 'Replace saved file');
  String personalCaptionsInclude(String v0) => _text(
    'video.personalCaptionsInclude',
    'Include completed translation · {0}',
    [v0],
  );
  String get personalCaptionsConsent => _text(
    'video.personalCaptionsConsent',
    'Keep the picked subtitles and timing on this device with this download? The original file stays unchanged.',
  );
  String get personalCaptionsReplaceConsent => _text(
    'video.personalCaptionsReplaceConsent',
    'Replace the saved personal subtitles, timing and any saved translation with this selection? The original file stays unchanged.',
  );
  String get personalCaptionsDelete =>
      _text('video.personalCaptionsDelete', 'Remove saved file');
  String get personalCaptionsDeleteConsent => _text(
    'video.personalCaptionsDeleteConsent',
    'Remove the saved personal subtitles, timing and translation from this download? The original file stays unchanged.',
  );
  String get personalCaptionsSaved => _text(
    'video.personalCaptionsSaved',
    'Personal subtitles saved on this device.',
  );
  String get personalCaptionsRemoved => _text(
    'video.personalCaptionsRemoved',
    'Personal subtitles removed from this download.',
  );
  String get personalCaptionsFailed => _text(
    'video.personalCaptionsFailed',
    'Could not update personal subtitles. Refresh and try again.',
  );
  String get personalCaptionsChanged => _text(
    'video.personalCaptionsChanged',
    'The saved file changed. Refresh before continuing.',
  );
  String get personalCaptionsUnavailable => _text(
    'video.personalCaptionsUnavailable',
    'Could not read the saved personal subtitles.',
  );
  String get personalCaptionsLimit => _text(
    'video.personalCaptionsLimit',
    'Keep up to 6,000 cues and 5 MiB total. Try saving without the translation.',
  );
  String get personalCaptionsUnsupported => _text(
    'video.personalCaptionsUnsupported',
    'Update the reader server to save personal subtitles.',
  );
  String get videoFindCue => _text('video.findCue', 'Search transcript');
  String get videoPreviousMatch =>
      _text('video.previousMatch', 'Previous matching line');
  String get videoNextMatch => _text('video.nextMatch', 'Next matching line');
  String videoMatchCount(int index, int total) => _text(
    'video.matchCount',
    'Match {0} of {1}',
    [index.toString(), total.toString()],
  );
  String get videoPositionUnavailable => _text(
    'video.positionUnavailable',
    'Could not read the current playback position.',
  );
}
