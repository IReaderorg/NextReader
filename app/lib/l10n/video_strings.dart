part of 'app_strings.dart';

extension VideoStrings on AppStrings {
  String get videoPlayer =>
      _text('video.player', 'Video player');
  String get videoLocal =>
      _text('video.local', 'Play videos from this device');
  String get videoPrivate =>
      _text('video.private', 'Choose one video or several for a playlist. Your files stay on this device.');
  String get videoOpen =>
      _text('video.open', 'Choose videos');
  String get videoPrevious =>
      _text('video.previous', 'Previous video');
  String get videoNext =>
      _text('video.next', 'Next video');
  String get videoPlaylist =>
      _text('video.playlist', 'Playlist');
  String get videoCaptions =>
      _text('video.captions', 'Subtitles');
  String get videoCaptionFile =>
      _text('video.captionFile', 'Choose subtitle file');
  String get videoCaptionError =>
      _text('video.captionError', 'Choose a valid UTF-8 subtitle file up to 2 MB.');
  String get videoForward =>
      _text('video.forward', 'Forward 10 seconds');
  String get videoRewind =>
      _text('video.rewind', 'Back 10 seconds');
  String get videoNotPlayable =>
      _text('video.notPlayable', 'This video could not be played. Try a different file or quality.');
  String get videoUnsupported =>
      _text('video.unsupported', 'Video playback is unavailable on this device.');
  String get videoExpired =>
      _text('video.expired', 'This selection has expired. Refresh the list and choose again.');
  String get videoPermission =>
      _text('video.permission', 'The source no longer has permission to play this video.');
  String get videoBusy =>
      _text('video.busy', 'Close another player and try again.');
  String get videoUnavailable =>
      _text('video.unavailable', 'Could not open this video. Try again.');
  String get videoWatch =>
      _text('video.watch', 'Watch video');
  String get videoEpisodes =>
      _text('video.episodes', 'Episodes');
  String videoEpisode(String v0) =>
      _text('video.episode', 'Episode {0}', [v0]);
  String videoSeason(String v0) =>
      _text('video.season', 'Season {0}', [v0]);
  String videoSeasonEpisode(String v0, String v1) =>
      _text('video.seasonEpisode', 'Season {0} · Episode {1}', [v0, v1]);
  String get videoQuality =>
      _text('video.quality', 'Video quality');
  String videoConsent(String v0) =>
      _text('video.consent', 'Stream video and optional subtitles from {0}? This site will receive your IP address.', [v0]);
  String get videoNoEpisodes =>
      _text('video.noEpisodes', 'No playable videos are available for this title.');
  String videoSubtitleList(String v0) =>
      _text('video.subtitleList', 'Subtitles · {0}', [v0]);
  String get videoLocked =>
      _text('video.locked', 'Playback stopped when the app locked. Choose the video again to resume.');
  String get videoExpand =>
      _text('video.expand', 'Hide the app bar');
  String get videoCollapse =>
      _text('video.collapse', 'Show the app bar');
  String get videoTooMany =>
      _text('video.tooMany', 'Choose up to 256 videos at once.');
  String get videoLocalTrack =>
      _text('video.localTrack', 'Local subtitles');
  String get videoOriginalTrack =>
      _text('video.originalTrack', 'Original subtitles');
  String videoLanguageTrack(String v0) =>
      _text('video.languageTrack', 'Translated · {0}', [v0]);
  String videoTranslateProgress(String v0) =>
      _text('video.translateProgress', 'Translating subtitles · {0}%', [v0]);
  String get videoTranslateFailed =>
      _text('video.translateFailed', 'Subtitle translation stopped. You can try again or keep the original subtitles.');
  String get videoFileTypes =>
      _text('video.fileTypes', 'SRT, WebVTT, ASS, SSA · UTF-8 · 2 MB max');
  String get videoPickFirst =>
      _text('video.pickFirst', 'Select subtitles to translate.');
  String get videoOriginalAndTranslated =>
      _text('video.originalAndTranslated', 'Show both languages');
  String get videoLoadTrackFailure =>
      _text('video.loadTrackFailure', 'Could not load subtitles. Try another track or choose a file.');
  String get videoSubtitleDelay =>
      _text('video.subtitleDelay', 'Subtitle timing');
  String videoDelayValue(String v0) =>
      _text('video.delayValue', '{0} ms', [v0]);
  String get videoChangeQuality =>
      _text('video.changeQuality', 'Change quality');
  String get videoTranscript =>
      _text('video.transcript', 'Transcript');
  String get videoIntro =>
      _text('video.intro', 'Intro');
  String get videoOutro =>
      _text('video.outro', 'Credits');
  String get videoRecap =>
      _text('video.recap', 'Recap');
  String get videoPreview =>
      _text('video.preview', 'Preview');
  String get videoAd =>
      _text('video.ad', 'Advertisement');
  String get videoHighlight =>
      _text('video.highlight', 'Highlight');
  String get videoChapter =>
      _text('video.chapter', 'Chapter');
  String get videoChapters =>
      _text('video.chapters', 'Chapters');
  String get videoSkipSection =>
      _text('video.skipSection', 'Skip section');
  String get videoAutomatic =>
      _text('video.automatic', 'Auto');
  String get videoAudioTrack =>
      _text('video.audioTrack', 'Audio track');
  String get videoServers =>
      _text('video.servers', 'Playback options');
  String get videoPartial =>
      _text('video.partial', 'Some playback options aren’t available.');
  String get videoDevice =>
      _text('video.device', 'Best fit for this device');
  String get videoReload =>
      _text('video.reload', 'Refresh playback link');
  String get videoLive =>
      _text('video.live', 'Live');
  String get videoEmbedded =>
      _text('video.embedded', 'Embedded subtitles');
  String get videoEmbeddedHint =>
      _text('video.embeddedHint', 'Only text cues available to the decoder can be translated.');
  String get videoOffline =>
      _text('video.offline', 'Offline media');
  String get videoSaveOffline =>
      _text('video.saveOffline', 'Save offline');
  String get videoOfflineHint =>
      _text('video.offlineHint', 'Play saved videos and audio on this device.');
  String get videoOfflineEmpty =>
      _text('video.offlineEmpty', 'Open a video or audio track that allows downloads to save it here.');
  String videoOfflineConsent(String v0) =>
      _text('video.offlineConsent', 'Download this selection from {0}? It will use device storage. Subtitles from other files are kept separately.', [v0]);
  String videoOfflineRemove(String v0) =>
      _text('video.offlineRemove', 'Remove the saved media and any unfinished download for “{0}” from this device?', [v0]);
  String get videoOfflineResume =>
      _text('video.offlineResume', 'Open the original track in the same quality to resume.');
  String get videoOfflinePaused =>
      _text('video.offlinePaused', 'Paused');
  String get videoOfflineLoading =>
      _text('video.offlineLoading', 'Downloading');
  String get videoOfflineBlocked =>
      _text('video.offlineBlocked', 'Unlock the app and turn off incognito mode to use offline media.');
  String get videoOfflineChanged =>
      _text('video.offlineChanged', 'The file changed. Remove the partial download before starting again.');
  String get videoOfflineUnsupported =>
      _text('video.offlineUnsupported', 'This server doesn’t support safe resumable downloads for this track.');
  String get videoOfflineLimit =>
      _text('video.offlineLimit', 'There isn’t enough room for this download. Remove a saved file or choose a smaller track.');
  String get videoOfflineFailed =>
      _text('video.offlineFailed', 'Couldn’t save or read this file. Check storage and try again.');
  String videoOfflineProgress(String v0, String v1) =>
      _text('video.offlineProgress', '{0} of {1} MiB', [v0, v1]);
}
