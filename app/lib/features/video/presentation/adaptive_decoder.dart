// The engine serves a bounded, same-ticket fragment plan. This adapter only
// drives the browser media buffers and decoder controls. It never parses a
// remote playlist, receives an upstream URL, or accesses an account.
const adaptiveDecoder = r'''
function adaptiveDecoder(video, base, onError, resumeAt, autoplay, preferred) {
  const ms = new MediaSource();
  const address = URL.createObjectURL(ms);
  const scope = new AbortController();
  const stop = scope.signal;
  const quality = document.getElementById('variant');
  const audio = document.getElementById('language');
  const low = (navigator.deviceMemory || 4) <= 2 || (navigator.hardwareConcurrency || 4) <= 2;
  const ahead = low ? 10 : 24;
  let plan, lanes = [], timer, refreshTimer, epoch = 0, pending = false;
  let target = resumeAt, selected = preferred.quality, spoken = preferred.audio, estimate = 0;
  let stopped = false, fault = false, seekRevision = 0;
  function failed() {
    if (stopped || fault) return;
    fault = true;
    clearTimeout(timer);
    clearTimeout(refreshTimer);
    scope.abort();
    onError();
  }
  async function get(url, json) {
    if (typeof url !== 'string' || !url.startsWith(base + '/') ||
        !new URL(url).href.startsWith(base + '/')) throw Error();
    const response = await fetch(url, {
      signal: stop, cache: 'no-store', credentials: 'omit',
      redirect: 'error', referrerPolicy: 'no-referrer'
    });
    if (!response.ok) throw Error();
    return json ? response.json() : response.arrayBuffer();
  }
  function change(sb, action) {
    if (stop.aborted) return Promise.reject(Error());
    return new Promise((resolve, reject) => {
      function finish(event) {
        sb.removeEventListener('updateend', finish);
        sb.removeEventListener('error', finish);
        stop.removeEventListener('abort', finish);
        if (event && event.type === 'updateend') resolve(); else reject(Error());
      }
      sb.addEventListener('error', finish);
      sb.addEventListener('updateend', finish);
      stop.addEventListener('abort', finish);
      try { action(); } catch (_) { finish(); }
    });
  }
  function label(track) {
    return [track.language, track.label, track.height && (track.height + 'p')]
      .filter(Boolean).join(' · ') || track.id;
  }
  function options(selector, choices, automatic) {
    selector.options.length = automatic ? 1 : 0;
    for (const row of choices) selector.add(new Option(label(row), row.id));
    selector.hidden = choices.length <= 1;
  }
  function select(kind) {
    const rows = plan.tracks.filter(t => t.kind === kind);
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
    return rows.filter(t => !t.slow && (!t.height || t.height <= maximum) &&
        (!t.bandwidth || t.bandwidth <= budget)).pop() || rows[0];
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
  async function fill(lane, version) {
    const sb = lane.buffer;
    const time = target == null ? video.currentTime : target;
    let through = covers(sb.buffered, time);
    if (sb.buffered.length && sb.buffered.start(0) < time - ahead * 2) {
      await change(sb, () => sb.remove(0, time - ahead));
    }
    if (through - time > ahead) return false;
    const wanted = select(lane.track.kind);
    // Only switch at aligned fragment boundaries with the same decoder.
    if (wanted && wanted.id !== lane.track.id && wanted.mime === lane.track.mime &&
        wanted.segments.some(seg => Math.abs(start(seg) - through) < .05)) {
      lane.track = wanted;
      lane.initial = false;
      lane.last = null;
    }
    const row = lane.track;
    if (!lane.initial) {
      sb.timestampOffset = (row.timestamp_offset_ms || 0) / 1000;
      const bytes = await get(row.init, false);
      if (version !== epoch) return false;
      await change(sb, () => sb.appendBuffer(bytes));
      lane.initial = true;
    }
    const seg = row.segments.find(it => end(it) > through + .055);
    if (!seg) {
      lane.done = true;
      return false;
    }
    if (lane.last === seg.id && lane.seek === seekRevision && through > time) {
      return false;
    }
    const request = seekRevision;
    const begin = performance.now();
    const payload = await get(seg.url, false);
    if (version !== epoch || request !== seekRevision) return false;
    const elapsed = performance.now() - begin;
    if (row.kind === 'video' && elapsed > 25) {
      const speed = payload.byteLength * 8000 / elapsed;
      estimate = estimate ? estimate * .7 + speed * .3 : speed;
    }
    await change(sb, () => sb.appendBuffer(payload));
    lane.last = seg.id;
    lane.seek = request;
    lane.done = false;
    if (target != null && video.readyState >= 1 && lanes.every(l =>
        covers(l.buffer.buffered, target) > target)) {
      const position = target;
      target = null;
      if (Math.abs(video.currentTime - position) > .15) video.currentTime = position;
      if (autoplay && !document.hidden) video.play().catch(() => {});
    }
    return true;
  }
  function schedule(delay) {
    clearTimeout(timer);
    if (!stopped && !fault) timer = setTimeout(pump, delay);
  }
  async function pump() {
    if (stop.aborted || !lanes.length) return;
    if (pending) { schedule(120); return; }
    pending = true;
    const version = epoch;
    try {
      const progress = await Promise.all(lanes.map(lane => fill(lane, version)));
      if (version !== epoch || stop.aborted) return;
      if (!plan.live && lanes.every(l => l.done) && ms.readyState === 'open' &&
          lanes.every(l => !l.buffer.updating)) {
        ms.endOfStream();
      }
      if (!lanes.every(l => l.done)) schedule(progress.some(Boolean) ? 0 : 550);
    } catch (_) {
      if (version === epoch) failed();
    } finally { pending = false; }
  }
  function seek() {
    seekRevision++;
    for (const lane of lanes) lane.done = false;
    if (target != null && video.currentTime > 0) target = video.currentTime;
    schedule(0);
  }
  async function readPlan(initial) {
    const next = await get(base + '/stream.json', true);
    if (stop.aborted) return;
    next.tracks = next.tracks.filter(t => t.init && t.segments.length &&
      MediaSource.isTypeSupported(t.mime));
    next.tracks.sort((a, b) => (a.bandwidth || 0) - (b.bandwidth || 0) ||
      (a.height || 0) - (b.height || 0));
    if (!next.tracks.length) throw Error();
    if (initial) {
      const videoTracks = next.tracks.filter(t => t.kind === 'video');
      if (navigator.mediaCapabilities && navigator.mediaCapabilities.decodingInfo) {
        await Promise.all(videoTracks.slice(0, 12).map(async t => {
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
      options(quality, videos, true);
      options(audio, sound, false);
      quality.value = selected;
      plan = next;
      lanes = ['video', 'audio'].map(select).filter(Boolean).map(track => ({
        track, initial: false, done: false, buffer: ms.addSourceBuffer(track.mime)
      }));
      if (!lanes.length) throw Error();
      const soundLane = lanes.find(l => l.track.kind === 'audio');
      if (soundLane) audio.value = soundLane.track.id;
    } else {
      for (const lane of lanes) {
        const row = next.tracks.find(t => t.id === lane.track.id && t.mime === lane.track.mime);
        if (!row) throw Error();
        lane.track = row;
        lane.done = false;
      }
      plan = next;
    }
    const first = Math.max(...lanes.map(l => start(l.track.segments[0])));
    const last = Math.min(...lanes.map(l => end(l.track.segments[l.track.segments.length - 1])));
    if (initial) {
      ms.duration = plan.live ? Infinity : last;
      if (plan.live && !target) target = Math.max(first, last - 8);
      else target = Math.max(first, Math.min(target, Math.max(first, last - .2)));
    }
    if (plan.live) {
      if (ms.setLiveSeekableRange) ms.setLiveSeekableRange(first, last);
      if (video.currentTime < first && target == null) target = Math.max(first, last - 8);
      refreshTimer = setTimeout(() => readPlan(false).catch(failed),
        Math.min(30000, Math.max(2000, plan.refresh_ms || 5000)));
    }
    schedule(0);
  }
  ms.addEventListener('sourceopen', () => readPlan(true).catch(failed), {once:true});
  video.addEventListener('seeking', seek);
  return {
    address,
    pause() { autoplay = false; },
    close() {
      stopped = true;
      ++epoch;
      clearTimeout(timer);
      clearTimeout(refreshTimer);
      scope.abort();
      video.removeEventListener('seeking', seek);
      URL.revokeObjectURL(address);
    }
  };
}
''';
