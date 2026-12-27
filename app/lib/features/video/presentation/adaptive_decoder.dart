// The engine serves a bounded, same-ticket fragment plan. This adapter only
// drives the browser media buffers and decoder controls. It never parses a
// remote playlist, receives an upstream URL, or accesses an account.
const adaptiveDecoder = r'''
function adaptiveDecoder(video, base, onError, resumeAt, autoplay, preferred, onReady,
                         requireSelection, onTrackFailed) {
  const ms = new MediaSource();
  const address = URL.createObjectURL(ms);
  const scope = new AbortController();
  const stop = scope.signal;
  const quality = document.getElementById('variant');
  const audio = document.getElementById('language');
  const low = (navigator.deviceMemory || 4) <= 2 || (navigator.hardwareConcurrency || 4) <= 2;
  const ahead = low ? 10 : 24;
  const capacity = (low ? 3 : 8) * 1024 * 1024 * 8;
  let plan, lanes = [], timer, refreshTimer, epoch = 0, pending = false;
  let pumpAgain = false;
  let variants = [], refreshing = false, missed = 0, retries = 0;
  let liveStart = 0, liveEdge = 0, hiddenPause = false;
  let target = resumeAt, selected = preferred.quality, spoken = preferred.audio, estimate = 0;
  let committedQuality = '', choiceRevision = 0, committing = false;
  let stopped = false, fault = false, seekRevision = 0;
  function disconnect() {
    if (stop.aborted) return;
    clearTimeout(timer);
    clearTimeout(refreshTimer);
    ms.removeEventListener('sourceopen', openPlan);
    video.removeEventListener('seeking', seek);
    video.removeEventListener('loadedmetadata', ready);
    video.removeEventListener('play', wake);
    document.removeEventListener('visibilitychange', visibility);
    scope.abort();
  }
  function failed() {
    if (stopped || fault) return;
    fault = true;
    disconnect();
    audio.hidden = true;
    audio.options.length = 0;
    onError();
  }
  async function get(url, json) {
    if (typeof url !== 'string' || !url.startsWith(base + '/') ||
        !new URL(url).href.startsWith(base + '/')) throw Error();
    try {
      const response = await fetch(url, {
        signal: stop, cache: 'no-store', credentials: 'omit',
        redirect: 'error', referrerPolicy: 'no-referrer'
      });
      if (!response.ok) {
        const error = Error();
        error.temporary = response.status >= 500;
        error.expiredFragment = !json && (response.status === 404 || response.status === 410);
        throw error;
      }
      return await (json ? response.json() : response.arrayBuffer());
    } catch (error) {
      if (error instanceof TypeError) error.temporary = true;
      throw error;
    }
  }
  function change(sb, action) {
    if (stop.aborted) return Promise.reject(Error());
    return new Promise((resolve, reject) => {
      function finish(event, error) {
        sb.removeEventListener('updateend', finish);
        sb.removeEventListener('error', finish);
        stop.removeEventListener('abort', finish);
        if (event && event.type === 'updateend') resolve(); else reject(error || Error());
      }
      sb.addEventListener('error', finish);
      sb.addEventListener('updateend', finish);
      stop.addEventListener('abort', finish);
      try { action(); } catch (error) { finish(null, error); }
    });
  }
  function label(track) {
    return [track.language, track.label, track.height && (track.height + 'p')]
      .filter(Boolean).join(' · ') || track.id;
  }
  function hint(track) {
    if (!track) return null;
    const label = track.label || '';
    if (track.kind === 'audio') {
      const language = track.language || '';
      // The host can use the manifest-local ID as an unnamed track's label.
      // It identifies a menu choice here, not a language on another server.
      return language.trim() || (label !== track.id && label.trim()) ? {language, label} : null;
    }
    const height = track.height || 0;
    return height > 0 || label.trim() ? {height, label} : null;
  }
  function audioIdentity(track) {
    if (!track) return null;
    const {id, mime, language, label} = track;
    return {id, mime, language, label};
  }
  function sameAudio(row, prior) {
    return row.id === prior.id && row.mime === prior.mime &&
      (row.language || '') === (prior.language || '') &&
      (row.label || '') === (prior.label || '');
  }
  function restoreId(rows, id, wanted) {
    if (id) return rows.some(row => row.id === id) ? id : '';
    if (!wanted) return '';
    const matches = rows.filter(row => {
      const metadata = hint(row);
      if (!metadata || metadata.label !== (wanted.label || '')) return false;
      return row.kind === 'audio'
        ? metadata.language === (wanted.language || '')
        : metadata.height === (wanted.height || 0);
    });
    return matches.length === 1 ? matches[0].id : '';
  }
  function preference() {
    if (!plan) return {
      audio:spoken || '', quality:selected || '',
      audioIdentity:preferred.audioIdentity || null,
      audioHint:preferred.audioHint || null, qualityHint:preferred.qualityHint || null
    };
    const sound = variants.find(row => row.kind === 'audio' && row.id === spoken);
    const picture = selected && variants.find(row => row.kind === 'video' && row.id === selected);
    const soundHint = hint(sound);
    const ambiguous = soundHint && variants.some(row => row.kind === 'audio' && row !== sound &&
      (row.language || '') === soundHint.language && (row.label || '') === soundHint.label);
    return {audio:spoken || '', quality:selected || '', audioIdentity:audioIdentity(sound),
      audioHint:ambiguous ? null : soundHint, qualityHint:hint(picture)};
  }
  // A lane can have several renditions queued ahead of the playhead.
  // Record only successful appends, retaining no fragments or ticket URLs.
  function remember(lane, row, piece) {
    const from = start(piece), to = end(piece);
    const name = hint(row) ? label(row) : '';
    const spans = [];
    for (const span of lane.spans) {
      if (span.to <= from || span.from >= to) spans.push(span);
      else {
        if (span.from < from) spans.push({...span, to:from});
        if (span.to > to) spans.push({...span, from:to});
      }
    }
    const last = spans[spans.length - 1];
    if (last && last.to === from && last.name === name) last.to = to;
    else spans.push({from, to, name});
    lane.spans = spans.slice(-64);
  }
  function currentChoice() {
    const result = {quality:'', audio:'', automatic:!selected};
    if (stop.aborted || target != null || video.seeking || video.error ||
        ms.readyState === 'closed' || video.readyState < 2 ||
        video.src !== address || (video.currentSrc && video.currentSrc !== address)) {
      return result;
    }
    const at = video.currentTime;
    for (const lane of lanes) {
      const span = lane.spans.find(part => part.from <= at && at < part.to);
      if (!span) continue;
      const buffered = lane.buffer.buffered;
      for (let i = 0; i < buffered.length; i++) {
        if (buffered.start(i) <= at && at < buffered.end(i)) {
          result[lane.track.kind === 'audio' ? 'audio' : 'quality'] = span.name;
          break;
        }
      }
    }
    return result;
  }
  function options(selector, choices, automatic) {
    selector.options.length = automatic ? 1 : 0;
    for (const row of choices) {
      const option = new Option(label(row), row.id);
      if (row.kind === 'audio') option.audioIdentity = audioIdentity(row);
      selector.add(option);
    }
    selector.hidden = choices.length <= 1;
  }
  function select(kind) {
    const rows = variants.filter(t => t.kind === kind);
    if (!rows.length) return null;
    if (kind === 'audio') {
      return rows.find(t => t.id === spoken) ||
        rows.find(t => t.language === navigator.language) || rows[0];
    }
    const explicit = rows.find(t => t.id === selected);
    if (explicit) return explicit;
    const maximum = Math.min(low ? 540 : 2160,
      Math.max(360, video.clientHeight * Math.min(devicePixelRatio || 1, 2)));
    const budget = estimate ? estimate * .72 : (low ? 950000 : 2600000);
    return rows.filter(t => !t.unavailable && !t.slow && (!t.height || t.height <= maximum) &&
        (!t.bandwidth || t.bandwidth <= budget)).pop() || rows.find(t => !t.unavailable) || rows[0];
  }
  function covers(buffer, position) {
    for (let i = 0; i < buffer.length; i++) {
      if (buffer.start(i) - .055 <= position && buffer.end(i) - .055 > position) {
        return buffer.end(i);
      }
    }
    return position;
  }
  function start(item) { return item.start_ms / 1000; }
  function end(item) { return (item.start_ms + item.duration_ms) / 1000; }
  function nextPiece(segments, after) {
    let left = 0, right = segments.length;
    while (left < right) {
      const middle = (left + right) >> 1;
      if (end(segments[middle]) <= after + .055) left = middle + 1;
      else right = middle;
    }
    return segments[left];
  }
  function choose(preference) {
    if (stop.aborted || target != null || refreshing || committing || !plan) return false;
    const sound = lanes.find(l => l.track.kind === 'audio');
    if (sound && preference.audio !== sound.track.id) return false;
    const lane = lanes.find(l => l.track.kind === 'video');
    if (!lane) return false;
    if (preference.quality && lane.track.id !== preference.quality) {
      const desired = plan.tracks.find(row => row.kind === 'video' &&
        row.id === preference.quality && row.mime === lane.track.mime);
      if (!desired || lane.done) return false;
      const through = covers(lane.buffer.buffered, video.currentTime);
      const next = nextPiece(desired.segments, through);
      // Reuse an aligned buffered lane. Leave already decoded pictures on
      // screen and apply the new selection at the next fragment boundary.
      if (!next || Math.abs(start(next) - through) >= .05) return false;
    }
    spoken = preference.audio;
    selected = preference.quality;
    choiceRevision++;
    if (!selected || lane.track.id === selected) committedQuality = selected;
    schedule(0);
    return true;
  }
  function restoreQuality() {
    choiceRevision++;
    selected = quality.value = committedQuality;
    onTrackFailed(selected);
  }
  async function append(sb, payload) {
    try {
      await change(sb, () => sb.appendBuffer(payload));
    } catch (error) {
      const before = video.currentTime - 1;
      if (error.name !== 'QuotaExceededError' || !sb.buffered.length ||
          before <= sb.buffered.start(0)) throw error;
      await change(sb, () => sb.remove(0, before));
      await change(sb, () => sb.appendBuffer(payload));
    }
  }
  function ready() {
    if (stop.aborted || target == null || !lanes.length || video.readyState < 1 ||
        !lanes.every(l => covers(l.buffer.buffered, target) > target)) return;
    const position = target;
    target = null;
    if (Math.abs(video.currentTime - position) > .15) video.currentTime = position;
    if (autoplay && !document.hidden) video.play().catch(() => {});
    autoplay = false;
    onReady();
  }
  async function fill(lane, version, allowSwitch = true) {
    const sb = lane.buffer;
    const request = seekRevision;
    const time = target == null ? video.currentTime : target;
    const through = covers(sb.buffered, time);
    const horizon = Math.min(ahead, Math.max(4, capacity / (lane.track.bandwidth || 1)));
    if (sb.buffered.length && sb.buffered.start(0) < time - horizon * 2) {
      await change(sb, () => sb.remove(0, time - horizon));
      if (request !== seekRevision) return false;
    }
    if (through - time > horizon) return false;
    const desired = select(lane.track.kind);
    const wanted = desired && plan.tracks.find(track =>
      track.kind === lane.track.kind && track.id === desired.id);
    // Keep the working lane intact until both parts of the replacement
    // are available. No decoder or timestamp changes on a failed fetch.
    const next = allowSwitch && !refreshing && wanted && wanted.id !== lane.track.id &&
      wanted.mime === lane.track.mime && nextPiece(wanted.segments, through);
    if (next && Math.abs(start(next) - through) < .05) {
      const revision = choiceRevision;
      const preference = selected;
      const current = () => !stop.aborted && version === epoch &&
        request === seekRevision && revision === choiceRevision &&
        preference === selected && plan.tracks.includes(wanted);
      let init, payload;
      try {
        init = await get(wanted.init, false);
        if (!current()) return false;
        payload = await get(next.url, false);
        if (!init.byteLength || !payload.byteLength) throw Error();
      } catch (_) {
        if (!current()) return false;
        if (preference && wanted.kind === 'video') {
          restoreQuality();
        } else {
          // Avoid repeatedly choosing an unreachable automatic rendition.
          desired.unavailable = true;
        }
        return fill(lane, version, false);
      }
      if (!current()) return false;
      // Once the init has entered the decoder, a conflicting selection
      // must use the player's replacement path rather than interleave appends.
      committing = true;
      try {
        sb.timestampOffset = (wanted.timestamp_offset_ms || 0) / 1000;
        await append(sb, init);
        if (!current()) {
          lane.initial = false;
          return false;
        }
        if (lane.sequence) sb.timestampOffset = start(next);
        await append(sb, payload);
      } finally {
        committing = false;
      }
      if (stop.aborted || version !== epoch) return false;
      remember(lane, wanted, next);
      if (!current()) {
        lane.initial = false;
        return false;
      }
      lane.track = wanted;
      if (wanted.kind === 'video') committedQuality = selected;
      desired.unavailable = false;
      lane.initial = true;
      lane.last = next.id;
      lane.seek = request;
      lane.done = false;
      ready();
      return true;
    }
    const row = lane.track;
    // An in-flight append may have taken the last aligned boundary since
    // choose() inspected it. Never leave a manual selection pending forever.
    if (allowSwitch && !refreshing && row.kind === 'video' && selected &&
        selected !== row.id && wanted && !plan.live) restoreQuality();
    if (!lane.initial) {
      sb.timestampOffset = (row.timestamp_offset_ms || 0) / 1000;
      const bytes = await get(row.init, false);
      if (version !== epoch) return false;
      await append(sb, bytes);
      lane.initial = true;
      if (request !== seekRevision) return false;
    }
    const seg = nextPiece(row.segments, through);
    if (!seg) {
      lane.done = true;
      return false;
    }
    if (lane.last === seg.id && lane.seek === seekRevision) {
      // The decoder may round an end timestamp down. Wait for a seek or
      // window change rather than downloading that same fragment in a loop.
      if (through === time && !plan.live) throw Error();
      return false;
    }
    const begin = performance.now();
    let payload;
    try {
      payload = await get(seg.url, false);
    } catch (error) {
      // The other lane may still be fetching when the user seeks again.
      // Only fragment failures belong to a particular seek.
      return {error, request};
    }
    if (version !== epoch || request !== seekRevision || stop.aborted) return false;
    if (row !== lane.track && !lane.track.segments.some(part => part.id === seg.id)) {
      return false;
    }
    const elapsed = performance.now() - begin;
    if (row.kind === 'video' && elapsed > 25) {
      const speed = payload.byteLength * 8000 / elapsed;
      estimate = estimate ? estimate * .7 + speed * .3 : speed;
    }
    if (lane.sequence) sb.timestampOffset = start(seg);
    await append(sb, payload);
    if (stop.aborted || version !== epoch) return false;
    remember(lane, row, seg);
    if (request !== seekRevision) return false;
    lane.last = seg.id;
    lane.seek = request;
    lane.done = false;
    ready();
    return true;
  }
  function schedule(delay) {
    clearTimeout(timer);
    if (!stopped && !fault) timer = setTimeout(pump, delay);
  }
  async function pump() {
    if (stop.aborted || !lanes.length) return;
    // A seek, menu choice or plan refresh can land during a slow append.
    // Wake once on completion instead of polling the same in-flight work.
    if (pending) { pumpAgain = true; return; }
    pending = true;
    const version = epoch;
    const request = seekRevision;
    try {
      const progress = await Promise.all(lanes.map(lane =>
        fill(lane, version).catch(error => ({error}))));
      if (version !== epoch || stop.aborted) return;
      const problem = progress.find(result => result && result.error &&
        (result.request == null || result.request === seekRevision));
      if (problem) throw problem.error;
      // seek() already scheduled the new position. Don't delay that pump
      // or end the stream using the previous position's lane results.
      if (request !== seekRevision) return;
      const advanced = progress.includes(true);
      if (advanced) retries = 0;
      ready();
      if (!plan.live && lanes.every(l => l.done) && ms.readyState === 'open' &&
          lanes.every(l => !l.buffer.updating)) {
        ms.endOfStream();
      }
      if (!lanes.every(l => l.done) && (!video.paused || target != null)) {
        schedule(advanced ? 0 : 550);
      }
    } catch (error) {
      if (version !== epoch || stop.aborted) return;
      // Keep the existing retry delay authoritative after a fragment error.
      pumpAgain = false;
      if (plan.live && (error.temporary || error.expiredFragment) && ++retries <= 2) {
        scheduleRefresh(500 * retries);
      } else failed();
    } finally {
      pending = false;
      if (pumpAgain) {
        pumpAgain = false;
        schedule(0);
      }
    }
  }
  function scheduleRefresh(delay) {
    clearTimeout(refreshTimer);
    if (!stop.aborted) refreshTimer = setTimeout(refresh, delay);
  }
  async function refresh() {
    if (stop.aborted || refreshing || !plan.live) return;
    if (video.paused && document.hidden && target == null) {
      hiddenPause = true;
      pumpAgain = false;
      clearTimeout(timer);
      return;
    }
    refreshing = true;
    try {
      await readPlan(false);
      missed = 0;
    } catch (error) {
      if (!stop.aborted && error.temporary && ++missed <= 2) {
        scheduleRefresh(missed * 1000);
      } else failed();
    } finally { refreshing = false; }
  }
  function wake() {
    if (hiddenPause) {
      hiddenPause = false;
      seekRevision++;
      scheduleRefresh(0);
    } else schedule(0);
  }
  function visibility() {
    if (!document.hidden && hiddenPause) wake();
  }
  function seek() {
    seekRevision++;
    for (const lane of lanes) lane.done = false;
    if (plan?.live && (video.currentTime < liveStart ||
        (!plan.seekable && Math.abs(video.currentTime - liveEdge) > .25))) {
      target = liveEdge;
    } else if (target != null && video.currentTime > 0) target = video.currentTime;
    schedule(0);
  }
  async function readPlan(initial) {
    let path = '/stream.json';
    const partial = !initial && plan.selective_hls;
    if (partial) {
      // The first plan contains every rendition. Refresh only the current
      // lanes and a pending switch, retaining the device's decoder decisions.
      const ids = new Set(lanes.map(lane => lane.track.id));
      for (const lane of lanes) {
        const desired = select(lane.track.kind);
        if (desired && desired.mime === lane.track.mime) ids.add(desired.id);
      }
      path = '/stream/' + Array.from(ids).join(',') + '.json';
    }
    const next = await get(base + path, true);
    if (stop.aborted) return;
    next.tracks = next.tracks.filter(t => t.init && t.segments.length &&
      MediaSource.isTypeSupported(t.mime));
    next.tracks.sort((a, b) => (a.bandwidth || 0) - (b.bandwidth || 0) ||
      (a.height || 0) - (b.height || 0));
    if (!next.tracks.length) throw Error();
    if (initial) {
      const videoTracks = next.tracks.filter(t => t.kind === 'video');
      if (navigator.mediaCapabilities && navigator.mediaCapabilities.decodingInfo) {
        await Promise.all(videoTracks.slice(0, low ? 4 : 12).map(async t => {
          if (!t.width || !t.height || !t.bandwidth) return;
          try {
            const info = await navigator.mediaCapabilities.decodingInfo({
              type: 'media-source', video: {contentType: t.mime, width: t.width,
                height: t.height, bitrate: t.bandwidth, framerate: 30}
            });
            t.slow = !info.smooth;
            if (!info.supported) t.unsupported = true;
          } catch (_) {}
        }));
      }
      if (stop.aborted) return;
      next.tracks = next.tracks.filter(t => !t.unsupported);
      if (videoTracks.length && !next.tracks.some(t => t.kind === 'video')) throw Error();
      const videos = next.tracks.filter(t => t.kind === 'video');
      const sound = next.tracks.filter(t => t.kind === 'audio');
      // A replacement decoder must not silently accept a different audio
      // rendition that has inherited the requested manifest position.
      if (spoken && preferred.audioIdentity &&
          !sound.some(row => row.id === spoken && sameAudio(row, preferred.audioIdentity))) {
        if (requireSelection) throw Error();
        // A fresh retry can still restore a unique language/label hint.
        spoken = '';
      }
      if (requireSelection && ((selected && !videos.some(t => t.id === selected)) ||
          (spoken && !sound.some(t => t.id === spoken)))) throw Error();
      selected = restoreId(videos, selected, preferred.qualityHint);
      spoken = restoreId(sound, spoken, preferred.audioHint);
      committedQuality = selected;
      options(quality, videos, true);
      options(audio, sound, false);
      quality.value = selected;
      plan = next;
      // Keep selection metadata independent of rotating segment URLs.
      variants = next.tracks.map(({segments, init, ...choice}) => choice);
      lanes = ['video', 'audio'].map(select).filter(Boolean).map(choice => {
        const track = next.tracks.find(row => row.kind === choice.kind && row.id === choice.id);
        const buffer = ms.addSourceBuffer(track.mime);
        // A live fMP4 feed can begin at a nonzero decoder timestamp. Use
        // the host's monotonic window start for each complete HLS fragment.
        const sequence = !!next.selective_hls;
        if (sequence) buffer.mode = 'sequence';
        return {track, initial: false, done: false, buffer, sequence, spans:[]};
      });
      if (!lanes.length) throw Error();
      const soundLane = lanes.find(l => l.track.kind === 'audio');
      if (soundLane) spoken = audio.value = soundLane.track.id;
    } else {
      for (const lane of lanes) {
        const row = next.tracks.find(t => t.kind === lane.track.kind &&
          t.id === lane.track.id && t.mime === lane.track.mime);
        if (!row || (row.kind === 'audio' && !sameAudio(row, lane.track))) throw Error();
        lane.track = row;
        lane.done = false;
      }
      // A selective live HLS response deliberately omits unused alternatives.
      // Only a complete plan can replace the menu, preserving the active ID.
      if (!partial && lanes.some(lane => lane.track.kind === 'audio')) {
        const old = variants.filter(t => t.kind === 'audio');
        const sound = next.tracks.filter(t => t.kind === 'audio');
        if (old.length !== sound.length || sound.some((row, i) => !sameAudio(row, old[i]))) {
          variants = variants.filter(t => t.kind !== 'audio')
            .concat(sound.map(({segments, init, ...choice}) => choice));
          options(audio, sound, false);
          audio.value = spoken;
        }
      }
      plan = next;
    }
    const first = Math.max(...lanes.map(l => start(l.track.segments[0])));
    const last = Math.min(...lanes.map(l => end(l.track.segments[l.track.segments.length - 1])));
    if (!Number.isFinite(first) || !Number.isFinite(last) || last <= first) throw Error();
    liveStart = first;
    liveEdge = Math.max(first, last - 8);
    if (initial) {
      ms.duration = plan.live ? Infinity : last;
      if (plan.live && (!target || !plan.seekable)) target = liveEdge;
      else if (!plan.live && !Number.isFinite(target)) target = first;
      else target = Math.max(first, Math.min(target, Math.max(first, last - .2)));
    }
    if (plan.live) {
      if (plan.seekable && ms.setLiveSeekableRange) ms.setLiveSeekableRange(first, last);
      const cursor = target == null ? video.currentTime : target;
      if (cursor < first || cursor >= last) {
        target = liveEdge;
        seekRevision++;
      }
      scheduleRefresh(Math.min(30000, Math.max(1000, plan.refresh_ms || 5000)));
    } else if (!initial && ms.clearLiveSeekableRange) {
      ms.clearLiveSeekableRange();
    }
    schedule(0);
  }
  function openPlan() {
    if (!stop.aborted) readPlan(true).catch(failed);
  }
  ms.addEventListener('sourceopen', openPlan, {once:true});
  video.addEventListener('seeking', seek);
  video.addEventListener('loadedmetadata', ready);
  video.addEventListener('play', wake);
  document.addEventListener('visibilitychange', visibility);
  return {
    address,
    choose,
    preference,
    currentChoice,
    position() { return target; },
    restoring() { return target != null; },
    willPlay() { return target != null && autoplay; },
    pause() { autoplay = false; },
    close() {
      if (stopped) return;
      stopped = true;
      ++epoch;
      disconnect();
      URL.revokeObjectURL(address);
    }
  };
}
''';
