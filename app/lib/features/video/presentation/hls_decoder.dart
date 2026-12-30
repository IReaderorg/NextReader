// hls.js 1.7.5, bundled with its Apache 2.0 notice. The engine owns
// all upstream HTTP and rewrites playlists to this one expiring ticket.
// The decoder never receives a provider URL, credential or guest script.
const hlsDecoder = r'''
function ticketHls(video, base, fail, position, _autoplay, preferred, ready) {
  const quality = document.getElementById('variant');
  const audio = document.getElementById('language');
  const low = (navigator.deviceMemory || 4) <= 2 || (navigator.hardwareConcurrency || 4) <= 2;
  const playlist = base + '/video.m3u8';
  // Reject any request outside the engine's rewritten resource table before
  // opening a browser connection, including URLs embedded in media metadata.
  class TicketLoader extends Hls.DefaultConfig.loader {
    load(context, config, callbacks) {
      const u = context.url;
      if (u !== playlist && !(typeof u === 'string' && u.startsWith(base + '/r/') &&
          /^[a-f0-9]{64}\.(m3u8|ts|bin|aac|mp3|m4s)$/.test(u.slice(base.length + 3)))) {
        callbacks.onError({code:403, text:''}, context, null, this.stats);
        return;
      }
      super.load(context, config, callbacks);
    }
  }
  const hls = new Hls({
    loader:TicketLoader, enableWorker:false, preferManagedMediaSource:false,
    enableWebVTT:false, enableIMSC1:false, enableCEA708Captions:false,
    enableID3MetadataCues:false, enableDateRangeMetadataCues:false,
    enableInterstitialPlayback:false, emeEnabled:false, debug:false,
    backBufferLength:low ? 8 : 20, maxBufferLength:low ? 10 : 24,
    maxMaxBufferLength:low ? 18 : 42, maxBufferSize:(low ? 6 : 16) * 1024 * 1024,
    startPosition:position > 0 ? position : -1, capLevelToPlayerSize:low,
    xhrSetup(xhr) { xhr.withCredentials = false; }
  });
  let closed = false, failed = false;
  let requested = '', sound = '', wantedAudio = preferred.audioHint;
  const label = t => [t.lang, t.name && t.name !== t.lang ? t.name : '']
    .filter(Boolean).join(' · ');
  const currentAudio = () => hls.audioTracks[hls.audioTrack];
  const currentQuality = () => hls.levels[hls.currentLevel];
  const id = (prefix, index) => index >= 0 ? prefix + index : '';
  // aN and vN are menu positions within one playlist, including on renewal
  // of the same ticket. Only carry a unique description to another list.
  function resolve(values, hint, matches) {
    if (!hint) return -1;
    const i = values.findIndex(row => matches(row, hint));
    return i < 0 || values.some((row,j) => i !== j && matches(row, hint)) ? -1 : i;
  }
  const language = value => (value || '').trim().toLowerCase().replaceAll('_', '-');
  const sameAudio = (row,hint) =>
    language(row.lang) === language(hint.language) &&
    (row.name || '') === (hint.label || '') &&
    !!(language(row.lang) || row.name?.trim());
  const sameQuality = (row,hint) => hint.height > 0 && row.height === hint.height;
  function audioHint(row) {
    if (!row) return null;
    const hint = {language:row.lang || '', label:row.name || ''};
    return resolve(hls.audioTracks,hint,sameAudio) >= 0 ? hint : null;
  }
  function showing() { return !closed && !failed; }
  function syncAudio() {
    if (!showing()) return;
    const rows = hls.audioTracks;
    audio.options.length = 0;
    rows.forEach((t,i) => audio.add(new Option(label(t) || String(i+1), id('a',i))));
    audio.hidden = rows.length < 2;
    sound = id('a',hls.audioTrack);
    audio.value = sound;
  }
  function restoreAudio() {
    if (!showing()) return;
    const a = resolve(hls.audioTracks,wantedAudio,sameAudio);
    if (a >= 0 && a !== hls.audioTrack) hls.audioTrack = a;
    syncAudio();
  }
  hls.on(Hls.Events.MANIFEST_PARSED, () => {
    if (!showing()) return;
    quality.options.length = 1;
    hls.levels.forEach((t,i) => quality.add(
      new Option(t.height ? t.height + 'p' : String(i+1), id('v',i))));
    quality.hidden = hls.levels.length < 2;
    const q = resolve(hls.levels,preferred.qualityHint,sameQuality);
    if (q >= 0) hls.loadLevel = q;
    quality.value = requested = id('v',q);
    restoreAudio();
  });
  hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, restoreAudio);
  hls.on(Hls.Events.AUDIO_TRACK_SWITCHED, () => { syncAudio(); if (showing()) ready(); });
  hls.on(Hls.Events.LEVEL_SWITCHED, () => { if (showing()) ready(); });
  hls.on(Hls.Events.ERROR, (_,e) => {
    if (!showing() || !e.fatal) return;
    failed = true;
    hls.stopLoad();
    fail();
  });
  try {
    hls.loadSource(playlist);
    hls.attachMedia(video);
  } catch (e) {
    closed = true;
    hls.destroy();
    throw e;
  }
  return {
    attached:true,
    address:video.src,
    choose(next) {
      if (!showing()) return false;
      const q = hls.levels.findIndex((_, i) => next.quality === id('v',i));
      const a = hls.audioTracks.findIndex((_, i) => next.audio === id('a',i));
      if ((next.quality && q < 0) || (next.audio && a < 0)) return false;
      if (a >= 0 && next.audio !== sound) {
        wantedAudio = audioHint(hls.audioTracks[a]);
        hls.audioTrack = a;
      }
      if (next.quality !== requested) hls.nextLevel = q;
      requested = next.quality;
      return true;
    },
    preference() {
      const t = currentAudio();
      const q = hls.levels.find((_, i) => requested === id('v',i));
      return {audio:sound, quality:requested,
        audioHint:wantedAudio || audioHint(t),
        qualityHint:resolve(hls.levels,q,sameQuality) >= 0 ? {height:q.height, label:''} : null};
    },
    currentChoice() {
      const h = currentQuality()?.height;
      return {audio:label(currentAudio() || {}), quality:h ? h+'p' : '', automatic:!requested};
    },
    // The outer player restores time and play intent on loadedmetadata, as
    // it does for native HLS. No auto-play on a late or hidden callback.
    close() {
      if (closed) return;
      closed = true;
      hls.destroy();
      audio.options.length = 0;
      quality.options.length = 1;
    }
  };
}
''';
