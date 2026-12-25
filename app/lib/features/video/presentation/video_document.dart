import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import 'adaptive_decoder.dart';

/// The decoder has access to a user-selected Blob or an expiring loopback
/// stream. All UI copy comes from AppStrings and all colors from the app.
String playerDocument(BuildContext context, String? address, {String? format, bool seekable = true}) {
  final s = context.l10n;
  final scheme = Theme.of(context).colorScheme;
  final direction = Directionality.of(context) == TextDirection.rtl
      ? 'rtl'
      : 'ltr';
  final locale = s.locale.toLanguageTag();
  final size = MediaQuery.textScalerOf(context).scale(16);
  String color(Color value) =>
      '#${(value.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  String escape(String text) => const HtmlEscape().convert(text);
  final local = address == null;
  final origin = local ? '' : 'http://127.0.0.1:*';
  final connect = local ? "'none'" : origin;
  final stream = local ? '' : escape(address);
  final mode = scheme.brightness == Brightness.dark ? 'dark' : 'light';
  final title = escape(s.videoPlayer);
  final choose = escape(s.videoOpen);
  final previous = escape(s.videoPrevious);
  final next = escape(s.videoNext);
  final queue = escape(s.videoPlaylist);
  final speed = escape(s.speed);
  final backward = escape(s.videoRewind);
  final forward = escape(s.videoForward);
  return '''
<!doctype html>
<html lang="${escape(locale)}" dir="$direction">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; media-src blob: $origin; connect-src $connect; base-uri 'none'; form-action 'none'; object-src 'none'">
<title>$title</title>
<style>
:root {
  color-scheme:$mode;
  --bg:${color(scheme.surface)};
  --fg:${color(scheme.onSurface)};
  --detail:${color(scheme.onSurfaceVariant)};
  --container:${color(scheme.surfaceContainer)};
  --primary:${color(scheme.primary)};
  --on-primary:${color(scheme.onPrimary)};
  --tonal:${color(scheme.secondaryContainer)};
  --on-tonal:${color(scheme.onSecondaryContainer)};
  --alert:${color(scheme.errorContainer)};
  --on-alert:${color(scheme.onErrorContainer)};
  font: ${size}px/1.45 system-ui, sans-serif;
  background:var(--bg);color:var(--fg);
}
* {box-sizing:border-box}
[hidden] {display:none!important}
body {margin:0;display:flex;flex-direction:column;height:100vh;height:100dvh}
button,select {
  color:var(--fg);background:var(--container);border:0;
  padding:0 16px;min-height:48px;min-width:48px;
  border-radius:28px;touch-action:manipulation;cursor:pointer;
  font:inherit;font-size:.9rem;font-weight:550;
}
button:focus-visible,select:focus-visible,video:focus-visible {
  outline:3px solid var(--primary);outline-offset:2px
}
button:hover,select:hover {background:var(--tonal);color:var(--on-tonal)}
button:disabled {opacity:.4;cursor:default}
button:active {opacity:.78}
button {display:inline-flex;align-items:center;justify-content:center;gap:8px}
button.primary {background:var(--primary);color:var(--on-primary);padding:10px 24px}
button.icon {padding:0;width:48px;flex-shrink:0}
svg {fill:currentColor;flex-shrink:0;width:24px;height:24px}
#choose {display:grid;place-items:center;flex:1;overflow:auto;padding:20px;text-align:center}
#choose section {max-width:380px}
#choose figure {
  margin:0 auto 20px;display:grid;place-items:center;
  width:88px;height:88px;border-radius:28px;background:var(--tonal);color:var(--on-tonal)
}
figure svg {width:44px;height:44px}
h1 {font-size:1.55rem;font-weight:550;line-height:1.18;margin:0;text-wrap:balance}
p {color:var(--detail);font-size:.94rem;margin:12px auto 24px;text-wrap:pretty}
#stage {display:flex;flex:1;min-height:90px;position:relative;background:black}
video {width:100%;height:100%;position:absolute;inset:0;object-fit:contain}
video::cue {font-family:system-ui,sans-serif;background:rgba(0,0,0,.76);color:white}
#tools {background:var(--bg);flex:none;max-height:42vh;overflow:auto}
nav {max-width:1024px;margin:auto;padding:8px 12px;display:flex;align-items:center;justify-content:center;gap:8px;flex-wrap:wrap}
#files {display:flex;align-items:center;gap:6px;max-width:100%;flex:1 1 270px;min-width:0}
#queue {flex:1;min-width:0;text-overflow:ellipsis}
#fileName {flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;unicode-bidi:plaintext}
#speed {max-width:9rem}
#controls select {max-width:min(36vw,14rem);text-overflow:ellipsis}
#controls {display:flex;align-items:center;justify-content:center;flex-wrap:wrap;gap:8px}
#notice {padding:12px 16px;max-height:30vh;overflow:auto;background:var(--alert);color:var(--on-alert);text-align:center}
#notice button {margin-inline-start:8px}
@media (max-width:510px) {
  #files {flex-basis:100%}
  #tools nav {padding:6px 10px;gap:4px}
}
@media (max-height:390px) {
  #choose figure {display:none}
  nav {padding:4px 8px;gap:4px}
  #files {flex-basis:180px}
}
</style>
</head>
<body data-stream="$stream" data-format="${escape(format ?? '')}" data-seekable="$seekable">
<div id="choose" ${local ? '' : 'hidden'}>
  <section>
    <figure aria-hidden="true">
      <svg viewBox="0 0 24 24"><path d="M4 3h16a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zm0 2v14h16V5H4zm5 2 8 5-8 5V7z" fill-rule="evenodd"/></svg>
    </figure>
    <h1>${escape(s.videoLocal)}</h1>
    <p>${escape(s.videoPrivate)}</p>
    <input id="input" type="file" accept="video/*,.mp4,.webm,.m4v,.mkv,.mov" multiple hidden>
    <button id="open" class="primary">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 5a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v2H5v9l2-7h16l-2 8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>
      $choose
    </button>
  </section>
</div>
<main id="stage" ${local ? 'hidden' : ''}>
  <video id="video" aria-label="$title" controls playsinline preload="metadata"
    controlslist="nodownload noremoteplayback" disablepictureinpicture></video>
</main>
<div id="notice" role="alert" hidden>
  <span id="format">${escape(s.videoNotPlayable)}</span>
  <span id="limit" hidden>${escape(s.videoTooMany)}</span>
  <button id="retry">${escape(s.retry)}</button>
</div>
<footer id="tools" ${local ? 'hidden' : ''}>
<nav aria-label="$title">
  <div id="files" ${local ? '' : 'hidden'}>
    <button id="browse" class="icon" title="$choose" aria-label="$choose">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M10 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-8l-2-2zM4 8h16v10H4V8z" fill-rule="evenodd"/></svg>
    </button>
    <button id="prev" class="icon" aria-label="$previous" title="$previous">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 5h2v14H6zm3 7 11 7V5z"/></svg>
    </button>
    <span id="fileName" dir="auto"></span>
    <select id="queue" title="$queue" aria-label="$queue"></select>
    <button id="next" class="icon" aria-label="$next" title="$next">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m4 5 11 7-11 7zm12 0h2v14h-2z"/></svg>
    </button>
  </div>
  <div id="controls" dir="ltr">
    <select id="variant" hidden aria-label="${escape(s.videoQuality)}" title="${escape(s.videoQuality)}">
      <option value="">${escape(s.videoAutomatic)}</option>
    </select>
    <select id="language" hidden aria-label="${escape(s.videoAudioTrack)}" title="${escape(s.videoAudioTrack)}"></select>
    <button id="back" class="icon" aria-label="$backward" title="$backward">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M11 3 6 7l5 4V8h2a6 6 0 1 1-6 6H5a8 8 0 1 0 8-8h-2z"/><text x="9" y="17" font-size="7" font-weight="bold">10</text></svg>
    </button>
    <select id="speed" title="$speed" aria-label="$speed"></select>
    <button id="forward" class="icon" aria-label="$forward" title="$forward">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m13 3 5 4-5 4V8h-2a6 6 0 1 0 6 6h2a8 8 0 1 1-8-8h2z"/><text x="7" y="17" font-size="7" font-weight="bold">10</text></svg>
    </button>
  </div>
</nav>
</footer>
<script>$adaptiveDecoder
$_mediaScript</script>
</body></html>
''';
}

// Render only plain timed text. Translation stays in the reader, and this
// surface receives no provider configuration, cookies or origin addresses.
const _mediaScript = r'''
(function () {
  'use strict';
  const byId = id => document.getElementById(id);
  const video = byId('video');
  const input = byId('input');
  const queue = byId('queue');
  const speed = byId('speed');
  const remote = document.body.dataset.stream;
  const embedded = window.parent !== window;
  const address = /^http:\/\/127\.0\.0\.1:\d{1,5}\/[0-9a-f]{64}$/;
  let files = [], index = 0, objectURL = '', current = '';
  let resume = null, rate = 1, generation = 0;
  let adaptive = null, playback = null, pending = null, deadline;
  let preferred = {audio:'', quality:''};
  let track = null, rows = [], visible = true, translated = false;
  let bilingual = false, delay = 0, repaint = 0;

  function notify(name, value) {
    if (embedded) {
      window.parent.postMessage('nextreader.' + name + (value == null ? '' : ':' + value), '*');
    } else if (window.flutter_inappwebview && name === 'item') {
      window.flutter_inappwebview.callHandler('nextReaderVideoItem');
    } else if (window.flutter_inappwebview && name === 'text') {
      window.flutter_inappwebview.callHandler('nextReaderVideoText', value);
    } else if (window.flutter_inappwebview && name === 'status') {
      window.flutter_inappwebview.callHandler('nextReaderVideoStatus', value);
    } else if (window.flutter_inappwebview && name === 'seek') {
      window.flutter_inappwebview.callHandler('nextReaderVideoSeek', value);
    }
  }

  function publishPosition() {
    if (!rows.length) return;
    let lo = 0, hi = rows.length;
    const time = Math.max(0, video.currentTime * 1000 - delay);
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (rows[mid].start <= time) lo = mid + 1;
      else hi = mid;
    }
    notify('seek', Math.max(0, lo - 1));
  }

  function caption(value) {
    return value.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  function line(row) {
    if (!translated || !row.translation) return row.text;
    return bilingual ? row.text + '\n' + row.translation : row.translation;
  }

  function apply(row) {
    const start = Math.max(0, row.start + delay) / 1000;
    const end = (row.end + delay) / 1000;
    if (end <= start) {
      if (row.cue) track.removeCue(row.cue);
      row.cue = null;
      return;
    }
    const text = line(row);
    if (!row.cue) {
      row.cue = new VTTCue(start, end, text);
      row.cue.id = String(row.index);
      track.addCue(row.cue);
    } else {
      if (row.cue.startTime !== start) row.cue.startTime = start;
      if (row.cue.endTime !== end) row.cue.endTime = end;
      if (row.cue.text !== text) row.cue.text = text;
    }
  }

  function redraw() {
    if (!track) return;
    track.mode = visible ? 'showing' : 'disabled';
    const id = ++repaint;
    let at = 0;
    function frame() {
      if (id !== repaint) return;
      const end = Math.min(rows.length, at + 128);
      for (; at < end; at++) apply(rows[at]);
      if (at < rows.length) requestAnimationFrame(frame);
    }
    frame();
  }

  function clearTrack() {
    ++repaint;
    if (track) {
      track.mode = 'disabled';
      for (const row of rows) {
        if (row.cue && row.cue.track === track) track.removeCue(row.cue);
      }
    }
    rows = [];
    translated = bilingual = false;
    visible = true;
    delay = 0;
  }

  function textTracks() {
    return Array.from(video.textTracks).filter(item => item !== track &&
      ['subtitles','captions'].includes(item.kind)).slice(0, 32);
  }

  let pendingTrack = 0;
  async function embeddedRequest(value) {
    const {id, slot} = value;
    pendingTrack = id;
    const rev = generation;
    const list = textTracks();
    const publish = body => notify('text', id + ':' + body);
    if (slot === -2) {
        const millis = seconds => Number.isFinite(seconds) && seconds > 0 &&
          seconds <= 0xffffffff / 1000 ? Math.round(seconds * 1000) : 0;
        publish(JSON.stringify([millis(video.currentTime), millis(video.duration)]));
      publish('end');
      return;
    }
    if (slot === -1) {
      publish(JSON.stringify(list.map(t => (t.label || t.language || '').slice(0, 128))));
      publish('end');
      return;
    }
    const selected = list[slot];
    if (!selected) { publish('invalid'); return; }
    const previous = selected.mode;
    selected.mode = 'hidden';
    let ok = false;
    try {
      for (let i=0; i<10 && (!selected.cues || !selected.cues.length); i++) {
        await new Promise(resolve => setTimeout(resolve, 75));
      }
      const cues = selected.cues;
      if (!cues || !cues.length || cues.length > 6000) throw Error();
      const count = cues.length;
      let budget = 2097152;
      for (let i=0; i<count; i+=64) {
        if (generation !== rev || pendingTrack !== id || cues.length !== count) throw Error();
        const batch = [];
        for (let j=i; j<Math.min(count,i+64); j++) {
          const cue = cues[j];
          if (typeof cue.text !== 'string' || cue.text.length > 1024) throw Error();
          batch.push([Math.round(cue.startTime * 1000), Math.round(cue.endTime * 1000), cue.text]);
        }
        const payload = JSON.stringify(batch);
        budget -= payload.length;
        if (budget < 0) throw Error();
        publish(payload);
        await new Promise(resolve => setTimeout(resolve, 0));
      }
      ok = true;
      publish('end');
    } catch (_) {
      publish('invalid');
    } finally {
      if (!ok) selected.mode = previous;
    }
  }

  function command(message) {
    const value = message.value;
    switch (message.action) {
      case 'play':
        if (playback && !pending) play();
        break;
      case 'pause':
        video.pause();
        if (resume) resume.play = false;
        if (adaptive) adaptive.pause();
        if (pending) pending.restore.play = false;
        break;
      case 'seek':
        if (playback?.seekable !== false && Number.isFinite(video.duration) && Number.isFinite(value)) {
          video.currentTime = Math.max(0, Math.min(video.duration, value / 1000));
        }
        break;
      case 'quality':
        if (playback && !pending && value && address.test(value.ticket) &&
            Number.isInteger(value.sequence) && value.sequence > 0) {
          const position = video.currentTime || 0;
          pending = {sequence:value.sequence, restore:{...playback, position, play:!video.paused}};
          deadline = setTimeout(() => status(false), 20000);
          openStream(value, value.seekable === false ? 0 : position, !video.paused);
        }
        break;
      case 'embedded':
        embeddedRequest(value);
        break;
      case 'reset':
        clearTrack();
        break;
      case 'append': {
        if (rows.length === 0) {
          for (const native of textTracks()) native.mode = 'disabled';
        }
        if (!track) {
          track = video.addTextTrack('subtitles', document.title);
          track.oncuechange = () => {
            const cue = track.activeCues && track.activeCues[0];
            if (cue && cue.id !== '') notify('seek', Number(cue.id));
          };
        }
        track.mode = visible ? 'showing' : 'disabled';
        const before = rows.length;
        for (const [start, end, text] of value) {
          const row = {start, end, index: rows.length, text: caption(text), cue: null, translation: ''};
          rows.push(row);
          apply(row);
        }
        if (before === 0 || rows[before].start <= video.currentTime * 1000) publishPosition();
        break;
      }
      case 'translated':
        value[1].forEach((text, i) => {
          const row = rows[value[0] + i];
          if (!row) return;
          row.translation = caption(text);
          if (translated) apply(row);
        });
        break;
      case 'display': {
        const changed = translated !== value.translated ||
            bilingual !== value.bilingual || delay !== value.delay;
        translated = value.translated;
        bilingual = value.bilingual;
        delay = value.delay;
        visible = value.visible;
        if (track) track.mode = visible ? 'showing' : 'disabled';
        if (changed) redraw();
        break;
      }
    }
  }

  window.nextReaderMedia = command;
  if (embedded) {
    window.addEventListener('message', event => {
      if (event.source !== window.parent || typeof event.data !== 'string') return;
      try { command(JSON.parse(event.data)); } catch (_) {}
    });
  }

  function alertUser(tooMany) {
    byId('notice').hidden = false;
    byId('limit').hidden = !tooMany;
    byId('format').hidden = tooMany;
    byId('retry').hidden = tooMany;
  }

  function play() {
    const pending = video.play();
    if (pending) pending.catch(() => {});
  }

  function status(ok) {
    if (!pending) return;
    const seq = pending.sequence;
    const restore = pending.restore;
    pending = null;
    clearTimeout(deadline);
    notify('status', ok ? seq : -seq);
    if (!ok) {
      openStream(restore, restore.position, restore.play);
    }
  }

  function failure() {
    if (pending) status(false);
    else {
      alertUser(false);
      if (playback) notify('status', 0);
    }
  }

  function openStream(source, position, shouldPlay) {
    if (!source || !address.test(source.ticket)) return;
    if (source.ticket !== playback?.ticket) {
      preferred = {audio:'', quality:''};
    }
    playback = source;
    const suffix = source.format === 'hls' ? '.m3u8' : source.format === 'dash' ? '.mpd' : '';
    const nativeHls = source.format === 'hls' &&
      video.canPlayType('application/vnd.apple.mpegurl') !== '';
    const useFragments = suffix && !nativeHls && typeof MediaSource !== 'undefined';
    byId('back').disabled = byId('forward').disabled = source.seekable === false;
    load(source.ticket + '/video' + suffix, position, shouldPlay, useFragments);
  }

  function load(url, position, shouldPlay, fragments) {
    const rev = ++generation;
    byId('notice').hidden = true;
    byId('variant').hidden = byId('language').hidden = true;
    video.pause();
    if (adaptive) {
      adaptive.close();
      adaptive = null;
    }
    if (fragments) {
      try {
        adaptive = adaptiveDecoder(video, playback.ticket,
          () => { if (rev === generation) failure(); }, position, shouldPlay, preferred);
      } catch (_) {
        failure();
        return;
      }
    }
    current = adaptive ? adaptive.address : url;
    resume = {position, play: shouldPlay, generation};
    video.src = current;
    video.load();
    if (!adaptive && position === 0 && shouldPlay) {
      resume.play = false;
      play();
    }
  }

  function changeTrack() {
    if (!adaptive || !playback) return;
    preferred = {audio:byId('language').value, quality:byId('variant').value};
    openStream(playback, video.currentTime || 0, !video.paused);
  }
  byId('variant').onchange = changeTrack;
  byId('language').onchange = () => {
    if (adaptive) changeTrack();
    else if (video.audioTracks) {
      for (let i=0; i<video.audioTracks.length; i++) {
        video.audioTracks[i].enabled = i === byId('language').selectedIndex;
      }
    }
  };

  function nativeTracks() {
    if (adaptive || !video.audioTracks) return;
    const selector = byId('language');
    selector.options.length = 0;
    for (let i=0; i<video.audioTracks.length; i++) {
      const row = video.audioTracks[i];
      selector.add(new Option(row.label || row.language || String(i + 1), i, false, row.enabled));
    }
    selector.hidden = selector.options.length < 2;
  }
  if (video.audioTracks) video.audioTracks.addEventListener('addtrack', nativeTracks);
  video.addEventListener('loadedmetadata', () => {
    if (!resume || video.currentSrc !== current || generation !== resume.generation) return;
    nativeTracks();
    video.playbackRate = rate;
    if (!adaptive) {
      if (playback?.seekable !== false && resume.position > 0) {
        video.currentTime = Number.isFinite(video.duration)
          ? Math.min(resume.position, video.duration) : resume.position;
      }
      if (resume.play) play();
    }
    resume = null;
    if (track) track.mode = visible ? 'showing' : 'disabled';
  });
  video.addEventListener('canplay', () => {
    if (video.currentSrc === current && video.readyState >= 3) status(true);
  });
  video.addEventListener('error', () => {
    if (current && video.error && video.currentSrc === current) failure();
  });
  video.addEventListener('seeked', publishPosition);
  video.addEventListener('ended', () => {
    if (index + 1 < files.length) select(index + 1);
  });
  video.addEventListener('ratechange', () => {
    if (resume || !Number.isFinite(video.playbackRate)) return;
    rate = video.playbackRate;
    if (![...speed.options].some(option => +option.value === rate)) {
      speed.add(new Option(rate + '×', rate));
    }
    speed.value = String(rate);
  });

  function select(number) {
    if (!files[number]) return;
    const previous = objectURL;
    index = number;
    queue.value = String(index);
    byId('prev').disabled = index === 0;
    byId('next').disabled = index + 1 >= files.length;
    byId('fileName').textContent = files[index].name;
    clearTrack();
    notify('item');
    objectURL = URL.createObjectURL(files[index]);
    load(objectURL, 0, true);
    if (previous) URL.revokeObjectURL(previous);
  }

  function seek(seconds) {
    if (playback?.seekable !== false && Number.isFinite(video.duration)) {
      video.currentTime = Math.max(0, Math.min(video.duration, video.currentTime + seconds));
    }
  }

  for (const value of [.5, .75, 1, 1.25, 1.5, 1.75, 2]) {
    const label = value.toLocaleString(document.documentElement.lang) + '×';
    speed.add(new Option(label, value, value === 1, value === 1));
  }
  speed.onchange = () => {
    rate = Number(speed.value);
    video.playbackRate = rate;
  };
  byId('back').onclick = () => seek(-10);
  byId('forward').onclick = () => seek(10);
  byId('retry').onclick = () => playback
    ? openStream(playback, video.currentTime || 0, true)
    : load(current, video.currentTime || 0, true);
  byId('prev').onclick = () => select(index - 1);
  byId('next').onclick = () => select(index + 1);
  queue.onchange = () => select(Number(queue.value));
  byId('browse').onclick = byId('open').onclick = () => input.click();
  input.onchange = () => {
    if (!input.files.length) return;
    if (input.files.length > 256) {
      input.value = '';
      alertUser(true);
      return;
    }
    files = Array.from(input.files);
    input.value = '';
    queue.options.length = 0;
    files.forEach((file, i) => queue.add(new Option(file.name, i)));
    byId('fileName').hidden = files.length > 1;
    byId('prev').hidden = byId('next').hidden = queue.hidden = files.length === 1;
    byId('choose').hidden = true;
    byId('stage').hidden = byId('tools').hidden = false;
    select(0);
  };
  window.addEventListener('keydown', event => {
    if (!current || event.altKey || event.ctrlKey || event.metaKey ||
        event.target.closest('button,select,input,video')) return;
    if (event.key === 'ArrowLeft') seek(-10);
    else if (event.key === 'ArrowRight') seek(10);
    else if (event.key === ' ' || event.key === 'k') video.paused ? play() : video.pause();
    else return;
    event.preventDefault();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) command({action:'pause'});
  });
  window.addEventListener('pagehide', () => {
    current = '';
    clearTimeout(deadline);
    if (adaptive) adaptive.close();
    video.pause();
    video.removeAttribute('src');
    video.load();
    if (objectURL) URL.revokeObjectURL(objectURL);
    files = [];
    clearTrack();
  });

  if (remote) {
    if (address.test(remote)) {
      video.crossOrigin = 'anonymous';
      openStream({ticket: remote, format:document.body.dataset.format,
        seekable: document.body.dataset.seekable === 'true'}, 0, true);
    } else {
      alertUser(false);
    }
  }
  notify('ready');
})();
''';
