import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_strings.dart';
import 'adaptive_decoder.dart';
import 'caption_appearance.dart';
import 'hls_decoder.dart';

/// The decoder has access to a user-selected Blob or an expiring loopback
/// stream. All UI copy comes from AppStrings and all colors from the app.
String playerDocument(
  BuildContext context,
  String? address, {
  String? format,
  bool seekable = true,
  bool live = false,
  int resumeMs = 0,
  bool progress = false,
  String hlsLibrary = '',
  bool flutterUi = false,
}) {
  final s = context.l10n;
  final scheme = Theme.of(context).colorScheme;
  final direction = Directionality.of(context) == TextDirection.rtl
      ? 'rtl'
      : 'ltr';
  final locale = s.locale.toLanguageTag();
  final size = MediaQuery.textScalerOf(context).scale(16);
  String color(Color value) =>
      '#${(value.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  // Only application presets become CSS. Messages carry two bounded indexes.
  const standard = CaptionSize.standard;
  final cueRules = [
    for (final preset in CaptionSize.values.skip(1))
      'video:not([controls])[data-caption-size="${preset.index}"]::cue,'
          'video[data-caption-size="${preset.index}"] + #captionBand {'
          'font-size:${preset.minimum}rem;'
          'font-size:clamp(${preset.minimum}rem,${preset.viewport}vmin,${preset.maximum}rem)}',
    for (final preset in CaptionContrast.values.skip(1))
      'video:not([controls])[data-caption-contrast="${preset.index}"]::cue,'
          'video[data-caption-contrast="${preset.index}"] + #captionBand span {'
          'background:${color(preset.background)};color:${color(preset.foreground)}}',
  ].join('\n');
  String escape(String text) => const HtmlEscape().convert(text);
  final local = address == null;
  final initial =
      !local && seekable && !live && resumeMs > 0 && resumeMs <= 0xffffffff
      ? resumeMs
      : 0;
  final origin = local ? '' : 'http://127.0.0.1:*';
  final connect = local ? "'none'" : origin;
  final stream = local ? '' : escape(address);
  final mode = scheme.brightness == Brightness.dark ? 'dark' : 'light';
  final title = escape(s.videoPlayer);
  final choose = escape(s.listeningChooseFiles);
  final previous = escape(s.listeningPreviousFile);
  final next = escape(s.listeningNextFile);
  final queue = escape(s.videoPlaylist);
  final speed = escape(s.speed);
  final backward = escape(s.videoRewind);
  final forward = escape(s.videoForward);
  final brightnessLabel = escape(s.brightness);
  final volumeLabel = escape(s.playerVolume);
  final lockLabel = escape(s.chapterFilterLocked);
  final unlockLabel = escape(s.unlockApp);
  final fitContain = escape(s.readingFlowFitPage);
  final fitCover = escape(s.readingFlowFitWidth);
  final fitFill = escape(s.readingFlowFitHeight);
  final repeat = !local || live || !seekable
      ? ''
      : '''
    <div id="repeatTools" hidden>
      <button id="markPoint" type="button" aria-describedby="repeatStatus"
        data-start="${escape(s.listeningRepeatStart)}" data-end="${escape(s.listeningRepeatEnd)}">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 7h10v3l4-4-4-4v3H5v6h2zm10 10H7v-3l-4 4 4 4v-3h12v-6h-2z"/></svg>
        <span dir="ltr">A–B</span>
      </button>
      <span id="repeatStatus" role="status" aria-atomic="true"
        data-hint="${escape(s.listeningRepeatHint)}" data-active="${escape(s.listeningRepeatActive)}"></span>
      <button id="clearRepeat" type="button" class="icon" hidden
        title="${escape(s.listeningRepeatClear)}" aria-label="${escape(s.listeningRepeatClear)}">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m6 4 6 6 6-6 2 2-6 6 6 6-2 2-6-6-6 6-2-2 6-6-6-6z"/></svg>
      </button>
    </div>
  ''';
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
  --surface-low:${color(scheme.surfaceContainerLow)};
  --fg:${color(scheme.onSurface)};
  --detail:${color(scheme.onSurfaceVariant)};
  --container:${color(scheme.surfaceContainer)};
  --surface-high:${color(scheme.surfaceContainerHigh)};
  --raised:${color(scheme.surfaceContainerHighest)};
  --edge:${color(scheme.outlineVariant)};
  --tray-border:color-mix(in srgb,var(--edge) 38%,transparent);
  --accent:${color(scheme.primaryContainer)};
  --on-accent:${color(scheme.onPrimaryContainer)};
  --primary:${color(scheme.primary)};
  --on-primary:${color(scheme.onPrimary)};
  --tonal:${color(scheme.secondaryContainer)};
  --on-tonal:${color(scheme.onSecondaryContainer)};
  --alert:${color(scheme.errorContainer)};
  --on-alert:${color(scheme.onErrorContainer)};
  --hud-fg:#ffffff;
  --hud-muted:rgba(255,255,255,.76);
  --hud-glass:rgba(16,18,24,.64);
  --hud-glass-hover:rgba(255,255,255,.18);
  --hud-ring:rgba(255,255,255,.14);
  --bright:1;
  font: ${size}px/1.45 system-ui, -apple-system, sans-serif;
  background:#000;color:var(--hud-fg);
}
* {box-sizing:border-box}
[hidden] {display:none!important}
body {
  margin:0;position:relative;display:flex;flex-direction:column;
  height:100vh;height:100dvh;overflow:hidden;background:#000;
  user-select:none;-webkit-user-select:none
}
button,select {
  color:var(--hud-fg);background:var(--hud-glass);border:1px solid var(--hud-ring);
  padding:0 14px;min-height:42px;min-width:42px;
  border-radius:999px;touch-action:manipulation;cursor:pointer;
  font:inherit;font-size:.84rem;font-weight:600;
  backdrop-filter:blur(12px);-webkit-backdrop-filter:blur(12px);
}
select option {background:#161922;color:#fff}
button:focus-visible,select:focus-visible,video:focus-visible,input:focus-visible {
  outline:3px solid var(--primary);outline-offset:2px
}
button:hover,select:hover {background:var(--hud-glass-hover);border-color:rgba(255,255,255,.26)}
button:disabled,select:disabled {opacity:.4;cursor:default}
button:active {opacity:.82}
button {display:inline-flex;align-items:center;justify-content:center;gap:6px}
button.primary {background:var(--primary);color:var(--on-primary);border-color:transparent;padding:10px 24px}
button.primary:hover {filter:brightness(1.08);background:var(--primary);color:var(--on-primary)}
button.icon {padding:0;width:42px;height:42px;flex-shrink:0}
svg {fill:currentColor;flex-shrink:0;width:22px;height:22px}
#choose {
  display:grid;place-items:center;flex:1;overflow:auto;padding:20px;text-align:center;
  background:radial-gradient(ellipse at 50% 42%,var(--container),var(--bg) 72%);
  color:var(--fg)
}
#choose section {max-width:420px;min-width:0;overflow-wrap:anywhere}
#choose figure {
  margin:14px auto 32px;display:grid;place-items:center;position:relative;isolation:isolate;
  width:156px;height:94px;color:var(--on-accent)
}
#choose figure::before,#choose figure::after {
  content:"";position:absolute;inset:0;border-radius:22px;z-index:-1;
  background:var(--tonal);transform:rotate(-9deg)
}
#choose figure::after {background:var(--accent);transform:rotate(4deg)}
figure svg {width:56px;height:56px;color:var(--primary)}
h1 {font-size:clamp(1.5rem,4vw,2rem);font-weight:650;letter-spacing:-.025em;line-height:1.18;margin:0;text-wrap:balance}
p {color:var(--detail);font-size:.94rem;margin:12px auto 26px;line-height:1.55;text-wrap:pretty}
#open {min-height:54px;padding-inline:28px;font-size:1rem}
#stage {
  position:relative;display:flex;flex:1;min-height:72px;width:100%;height:100%;
  background:#000;overflow:hidden
}
video {
  width:100%;height:100%;position:absolute;inset:0;object-fit:contain;
  filter:brightness(var(--bright));transition:filter 90ms linear
}
video[data-fit="cover"] {object-fit:cover}
video[data-fit="fill"] {object-fit:fill}
video:not([controls]) {touch-action:none}
#skipSection {
  position:absolute;bottom:118px;inset-inline-end:16px;max-width:calc(100% - 32px);z-index:8;
  background:rgba(16,18,24,.78);color:#fff;border:1px solid color-mix(in srgb,var(--primary) 65%,rgba(255,255,255,.22));
  padding:0 16px;min-height:42px;box-shadow:0 8px 24px rgba(0,0,0,.45)
}
body.hud-hidden #skipSection {bottom:22px}
#skipSection span {overflow:hidden;white-space:nowrap;text-overflow:ellipsis}
@media (max-height:240px) {#skipSection {display:none}}
#seekPreview {
  position:absolute;top:50%;left:50%;transform:translate(-50%,-50%);z-index:12;
  background:rgba(12,14,20,.82);color:#fff;border:1px solid rgba(255,255,255,.16);
  border-radius:999px;padding:10px 20px;font-size:1.05rem;font-weight:700;
  font-variant-numeric:tabular-nums;pointer-events:none;letter-spacing:.01em;
  backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);
  box-shadow:0 10px 30px rgba(0,0,0,.5)
}
#seekPreview[data-side] {
  padding:12px 18px;font-size:.98rem;font-weight:700;white-space:nowrap;
  transform:translateY(-50%);left:auto;border-radius:28px
}
#seekPreview[data-side=left] {left:7%}
#seekPreview[data-side=right] {right:7%}
#meterOsd {
  position:absolute;top:50%;left:50%;transform:translate(-50%,-50%);z-index:12;
  display:flex;flex-direction:column;align-items:center;gap:10px;
  background:rgba(12,14,20,.82);color:#fff;border:1px solid rgba(255,255,255,.16);
  border-radius:26px;padding:14px 16px;min-width:64px;pointer-events:none;
  backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);
  box-shadow:0 10px 30px rgba(0,0,0,.5)
}
#meterOsd[data-side=left] {left:18%}
#meterOsd[data-side=right] {left:82%}
#meterTrack {
  width:6px;height:108px;border-radius:99px;background:rgba(255,255,255,.22);
  overflow:hidden;display:flex;align-items:flex-end
}
#meterFill {
  width:100%;height:50%;border-radius:99px;background:var(--primary);
  transition:height 60ms linear
}
#meterValue {font-size:.82rem;font-weight:700;font-variant-numeric:tabular-nums}
#modeToast {
  position:absolute;top:18%;left:50%;transform:translateX(-50%);z-index:12;
  background:rgba(12,14,20,.82);color:#fff;border:1px solid rgba(255,255,255,.16);
  border-radius:999px;padding:8px 18px;font-size:.88rem;font-weight:650;pointer-events:none;
  backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);
  box-shadow:0 8px 24px rgba(0,0,0,.45)
}
#unlockPill {
  position:absolute;top:max(18px,env(safe-area-inset-top));inset-inline-start:18px;z-index:16;
  background:rgba(12,14,20,.78);color:#fff;border:1px solid rgba(255,255,255,.24);
  padding:0 16px;min-height:44px;box-shadow:0 8px 24px rgba(0,0,0,.5)
}
#centerHud {
  position:absolute;inset:0;display:flex;align-items:center;justify-content:center;
  gap:28px;pointer-events:none;z-index:6;
  transition:opacity 200ms cubic-bezier(.2,.8,.2,1),transform 200ms cubic-bezier(.2,.8,.2,1)
}
#centerHud button {pointer-events:auto}
#centerHud #back,#centerHud #forward {
  width:54px;height:54px;border-radius:50%;
  background:rgba(16,18,24,.62);border:1px solid rgba(255,255,255,.16);
  box-shadow:0 8px 24px rgba(0,0,0,.42)
}
#centerHud #back svg,#centerHud #forward svg {width:26px;height:26px}
#centerHud #toggle {
  width:68px;height:68px;border-radius:50%;
  background:var(--primary);color:var(--on-primary);border:0;
  box-shadow:0 12px 32px color-mix(in srgb,var(--primary) 42%,rgba(0,0,0,.6))
}
#centerHud #toggle svg {width:34px;height:34px}
body.hud-hidden #centerHud,body.mx-locked #centerHud {
  opacity:0;pointer-events:none;transform:scale(.94)
}
body.hud-hidden #centerHud button,body.mx-locked #centerHud button {pointer-events:none}
body.mx-locked #tools,body.hud-hidden #tools {
  opacity:0;pointer-events:none;transform:translateY(14px)
}
video::cue,#captionBand span {font-family:system-ui,sans-serif;background:rgba(0,0,0,.76);color:white}
#captionBand {
  position:absolute;inset-inline:4%;text-align:center;pointer-events:none;
  font-size:clamp(${standard.minimum}rem,${standard.viewport}vmin,${standard.maximum}rem);line-height:1.25;
  white-space:pre-line;overflow-wrap:anywhere;unicode-bidi:plaintext
}
#captionBand span {padding:0 .16em;box-decoration-break:clone;-webkit-box-decoration-break:clone}
$cueRules
#tools {
  position:absolute;inset-inline:0;bottom:0;z-index:9;
  background:linear-gradient(0deg,rgba(0,0,0,.92) 0%,rgba(0,0,0,.64) 64%,transparent 100%);
  padding-top:26px;padding-bottom:env(safe-area-inset-bottom);
  max-height:min(340px,62vh);overflow:auto;overscroll-behavior:contain;
  transition:opacity 200ms cubic-bezier(.2,.8,.2,1),transform 200ms cubic-bezier(.2,.8,.2,1)
}
nav {
  max-width:1120px;margin:auto;padding:0 16px 12px;
  display:flex;flex-direction:column;gap:8px
}
#timeline {
  width:100%;display:flex;align-items:center;gap:12px;min-width:0;min-height:36px;
  padding:0 4px
}
#utilityRow {
  width:100%;display:flex;align-items:center;justify-content:space-between;
  gap:8px;flex-wrap:wrap
}
#transport,#controls {
  display:flex;align-items:center;gap:6px;max-width:100%;flex-wrap:wrap
}
#controls:not(:has(> :not([hidden]))) {display:none}
#rendition {
  max-width:100%;font-size:.76rem;color:var(--hud-muted);overflow-wrap:anywhere;
  background:rgba(255,255,255,.10);border:1px solid rgba(255,255,255,.12);
  border-radius:999px;padding:4px 10px;line-height:1.2
}
#episodeAction {width:100%;min-width:0;text-align:center;margin-bottom:4px}
#nextEpisode {max-width:100%;padding:8px 20px;box-shadow:0 8px 24px rgba(0,0,0,.45)}
#nextEpisode span {min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
#time,#end {
  font-size:.82rem;font-variant-numeric:tabular-nums;color:var(--hud-muted);
  font-weight:650;text-shadow:0 1px 3px rgba(0,0,0,.8)
}
#time {color:#fff}
#live::before {content:"";display:inline-block;width:8px;height:8px;border-radius:50%;background:#ff4d4f;margin-inline-end:6px}
#time,#end,#live {flex:none}
#live {color:#fff;font-weight:700;font-size:.8rem;letter-spacing:.03em;margin-inline:auto;
  background:rgba(255,77,79,.22);border:1px solid rgba(255,77,79,.5);padding:3px 10px;border-radius:999px}
input[type=range] {margin:0;min-width:48px;height:36px;accent-color:var(--primary);cursor:pointer}
#position {flex:1;width:0}
@media (forced-colors:none) {
  #position {
    appearance:none;--played:0%;--buffered:0%;background:transparent
  }
  #position::-webkit-slider-runnable-track {
    height:5px;border-radius:99px;
    background:linear-gradient(to right,
      var(--primary) 0%,var(--primary) var(--played),
      rgba(255,255,255,.42) var(--played),rgba(255,255,255,.42) var(--buffered),
      rgba(255,255,255,.22) var(--buffered),rgba(255,255,255,.22) 100%);
    transition:height 120ms ease-out
  }
  #position:hover::-webkit-slider-runnable-track,#position:active::-webkit-slider-runnable-track {height:7px}
  #position::-moz-range-track {height:5px;border-radius:99px;background:rgba(255,255,255,.24)}
  #position::-moz-range-progress {height:5px;border-radius:99px;background:var(--primary)}
  #position::-webkit-slider-thumb {
    appearance:none;width:15px;height:15px;margin-top:-5px;border-radius:50%;
    background:#fff;border:2.5px solid var(--primary);
    box-shadow:0 0 0 3px rgba(0,0,0,.35);transition:transform 120ms ease-out
  }
  #position:hover::-webkit-slider-thumb,#position:active::-webkit-slider-thumb {transform:scale(1.22)}
  #position::-moz-range-thumb {
    width:15px;height:15px;border-radius:50%;background:#fff;border:2.5px solid var(--primary)
  }
  #volume {appearance:none;background:transparent;height:32px}
  #volume::-webkit-slider-runnable-track {height:4px;border-radius:99px;background:rgba(255,255,255,.28)}
  #volume::-webkit-slider-thumb {
    appearance:none;width:12px;height:12px;margin-top:-4px;border-radius:50%;background:#fff;border:0
  }
}
#controls button[aria-pressed=true],#transport button[aria-pressed=true] {
  background:color-mix(in srgb,var(--primary) 30%,rgba(16,18,24,.78));
  border-color:color-mix(in srgb,var(--primary) 75%,white);
  color:#fff
}
#controls select {font-variant-numeric:tabular-nums;max-width:min(34vw,12rem);text-overflow:ellipsis;padding:0 12px}
#controls #speed {max-width:min(36vw,7rem)}
@media (prefers-reduced-motion:no-preference) {
  button {transition:transform 110ms ease-out,background-color 140ms ease-out,border-color 140ms ease-out}
  button:enabled:active {transform:scale(.95)}
}
@media (prefers-reduced-motion:reduce) {
  #centerHud,#tools,video {transition:none}
}
#volume {width:76px}
#repeatTools {display:flex;align-items:center;gap:4px;flex-wrap:wrap}
#markPoint {padding:0 12px}
#repeatStatus {font-size:.8rem;color:var(--hud-muted);font-variant-numeric:tabular-nums;overflow-wrap:anywhere}
#repeatStatus:empty {display:none}
#speedNotice {flex-basis:100%;text-align:center;overflow-wrap:anywhere;color:var(--hud-muted);font-size:.8rem}
#files {
  display:flex;align-items:center;gap:6px;width:100%;min-width:0;
  background:rgba(16,18,24,.72);border:1px solid var(--hud-ring);
  border-radius:16px;padding:4px 6px;backdrop-filter:blur(12px)
}
#queueToggle {flex:1;min-width:0;padding:0 12px;background:rgba(255,255,255,.08);border:0;border-radius:12px}
#queueCount {font-variant-numeric:tabular-nums;color:var(--primary)}
#queueToggle[aria-expanded=true] {background:var(--primary);color:var(--on-primary)}
#queueToggle[aria-expanded=true] #queueCount {color:var(--on-primary)}
#fileName {font-weight:600;font-size:.86rem;color:#fff}
#fileName,#queueName {flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;unicode-bidi:plaintext}
#queuePanel {
  display:flex;flex-wrap:wrap;align-items:center;gap:8px;max-width:680px;margin:0 auto 12px;
  padding:12px 14px;background:rgba(16,18,24,.92);border:1px solid var(--hud-ring);
  border-radius:18px;backdrop-filter:blur(16px);color:#fff
}
#queueInfo {flex:1;min-width:0;font-size:.86rem;overflow-wrap:anywhere}
#queueInfo div:last-child {color:var(--hud-muted)}
#queueSearch,#queue {flex:1 1 240px;min-width:0;max-width:100%;text-overflow:ellipsis}
#queueSearch {
  font:inherit;color:#fff;background:rgba(255,255,255,.08);border:1px solid var(--hud-ring);
  padding:0 12px;min-height:42px;border-radius:12px
}
#queueActions {flex-basis:100%;display:flex;flex-wrap:wrap;justify-content:center;gap:8px}
#notice {
  position:absolute;top:max(14px,env(safe-area-inset-top));left:50%;transform:translateX(-50%);z-index:14;
  max-width:min(92vw,520px);padding:10px 16px;border-radius:16px;
  background:var(--alert);color:var(--on-alert);text-align:center;
  box-shadow:0 10px 30px rgba(0,0,0,.55)
}
#notice button {
  margin-inline-start:8px;background:var(--on-alert);color:var(--alert);border:0;min-height:36px
}
@media (max-width:650px) {
  nav {padding:0 10px 10px;gap:6px}
  #timeline {gap:8px}
  #volume {display:none}
  #centerHud {gap:18px}
  #centerHud #toggle {width:60px;height:60px}
  #centerHud #back,#centerHud #forward {width:48px;height:48px}
  #controls select {padding:0 10px}
}
@media (max-height:390px) {
  #choose figure {display:none}
  #centerHud {gap:22px}
  #centerHud #toggle {width:54px;height:54px}
  #centerHud #back,#centerHud #forward {width:44px;height:44px}
  nav {padding:0 10px 8px;gap:4px}
}
body.flutter-ui #centerHud,body.flutter-ui #tools,body.flutter-ui #skipSection,
body.flutter-ui #seekPreview,body.flutter-ui #meterOsd,body.flutter-ui #modeToast,
body.flutter-ui #unlockPill,body.flutter-ui #notice {display:none!important}
@media (max-width:360px),(max-height:480px) {
  #volume {display:none}
}
</style>
</head>
<body${flutterUi ? ' class="flutter-ui"' : ''} data-stream="$stream" data-format="${escape(format ?? '')}" data-seekable="$seekable"
  data-live="$live" data-resume="$initial" data-progress="${!local && progress}"
  data-caption-sizes="${CaptionSize.values.length}" data-caption-contrasts="${CaptionContrast.values.length}">
<div id="choose" ${local ? '' : 'hidden'}>
  <section>
    <figure aria-hidden="true">
      <svg viewBox="0 0 48 48"><circle cx="24" cy="24" r="22"/>
        <path fill="var(--on-primary)" d="M19 14q0-1 1-.5l15 10q.8.5 0 1l-15 10q-1 .5-1-.5z"/>
      </svg>
    </figure>
    <h1>${escape(s.listeningLocalMedia)}</h1>
    <p>${escape(s.listeningLocalPrivate)}</p>
    <input id="input" type="file" accept="video/*,audio/*,.mp4,.webm,.m4v,.mkv,.mov" multiple hidden>
    <button id="open" class="primary">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 5a2 2 0 0 1 2-2h5l2 2h7a2 2 0 0 1 2 2v2H5v9l2-7h16l-2 8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg>
      $choose
    </button>
  </section>
</div>
<main id="stage" ${local ? 'hidden' : ''}>
  <video id="video" aria-label="$title" controls tabindex="0" playsinline preload="metadata"
    controlslist="nodownload noremoteplayback" disablepictureinpicture></video>
  <div id="captionBand" hidden dir="auto"><span></span></div>
  <div id="centerHud" dir="ltr">
    <button id="back" class="icon" aria-label="$backward" title="$backward" aria-keyshortcuts="ArrowLeft j">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M11 3 6 7l5 4V8h2a6 6 0 1 1-6 6H5a8 8 0 1 0 8-8h-2z"/><text x="9" y="17" font-size="7" font-weight="bold">10</text></svg>
    </button>
    <button id="toggle" class="icon" aria-label="${escape(s.play)}"
      data-play="${escape(s.play)}" data-pause="${escape(s.pause)}" data-replay="${escape(s.videoReplay)}">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path id="playIcon" d="M7 4v16l13-8z"/></svg>
    </button>
    <button id="forward" class="icon" aria-label="$forward" title="$forward" aria-keyshortcuts="ArrowRight l">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m13 3 5 4-5 4V8h-2a6 6 0 1 0 6 6h2a8 8 0 1 1-8-8h2z"/><text x="7" y="17" font-size="7" font-weight="bold">10</text></svg>
    </button>
  </div>
  <span id="seekPreview" dir="ltr" hidden aria-hidden="true"></span>
  <div id="meterOsd" hidden aria-hidden="true" data-brightness="$brightnessLabel" data-volume="$volumeLabel">
    <svg id="meterIcon" viewBox="0 0 24 24"><path id="meterPath" d="M12 7a5 5 0 1 0 0 10 5 5 0 0 0 0-10z"/></svg>
    <div id="meterTrack"><div id="meterFill"></div></div>
    <span id="meterValue">100%</span>
  </div>
  <span id="modeToast" hidden aria-live="polite"></span>
  <button type="button" id="unlockPill" hidden aria-label="$unlockLabel" title="$unlockLabel">
    <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M18 8h-1V6a5 5 0 0 0-10 0v2H6a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V10a2 2 0 0 0-2-2zM9 6a3 3 0 0 1 6 0v2H9V6zm3 11a2 2 0 1 1 0-4 2 2 0 0 1 0 4z"/></svg>
    <span>$unlockLabel</span>
  </button>
  <button type="button" id="skipSection" hidden data-intro="${escape(s.listeningSkipIntro)}"
    data-recap="${escape(s.listeningSkipRecap)}" data-outro="${escape(s.listeningSkipOutro)}">
    <span></span>
    <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5v14l11-7zM17 5h2v14h-2z"/></svg>
  </button>
</main>
<div id="notice" role="alert" hidden>
  <span id="format">${escape(s.videoNotPlayable)}</span>
  <span id="limit" hidden>${escape(s.videoTooMany)}</span>
  <button id="retry">${escape(s.retry)}</button>
</div>
<footer id="tools" ${local ? 'hidden' : ''}>
<nav id="transportPanel" aria-label="$title">
  <div id="episodeAction" aria-live="polite" aria-atomic="true" hidden>
    <button id="nextEpisode" type="button" class="primary">
      <span dir="auto"></span>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 5v14l11-7zM17 5h2v14h-2z"/></svg>
    </button>
  </div>
  <div id="timeline" dir="ltr">
    <span id="time" aria-hidden="true">00:00</span>
    <input id="position" type="range" min="0" max="0" value="0" disabled
      aria-label="${escape(s.playerPosition)}">
    <span id="end" aria-hidden="true">00:00</span>
    <span id="live" hidden dir="auto">${escape(s.videoLive)}</span>
  </div>
  <div id="utilityRow">
    <div id="transport" dir="ltr">
      <button id="lockBtn" class="icon" aria-label="$lockLabel" title="$lockLabel"
        data-locked="$lockLabel" data-unlocked="$unlockLabel">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M18 8h-1V6a5 5 0 0 0-9.9-1h2.1A3 3 0 0 1 15 6v2H6a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V10a2 2 0 0 0-2-2zm0 12H6V10h12v10zm-6-3a2 2 0 1 0 0-4 2 2 0 0 0 0 4z"/></svg>
      </button>
      <button id="mute" class="icon" aria-label="${escape(s.playerMute)}"
        data-on="${escape(s.playerMute)}" data-off="${escape(s.playerUnmute)}">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 9v6h4l5 5V4L7 9z"/>
          <path id="sound" d="M14 8a4.5 4.5 0 0 1 0 8v-2a2.5 2.5 0 0 0 0-4zm0-4a8.5 8.5 0 0 1 0 16v-2a6.5 6.5 0 0 0 0-12z"/>
          <path id="silent" d="m15 9 2 2 2-2 1.5 1.5-2 2 2 2L19 16l-2-2-2 2-1.5-1.5 2-2-2-2z"/>
        </svg>
      </button>
      <input id="volume" type="range" min="0" max="100" step="1" value="100" aria-label="${escape(s.playerVolume)}">
      $repeat
      <div id="rendition" hidden>
        <bdi id="playingTracks"></bdi>
      </div>
    </div>
    <div id="controls">
      <select id="speed" hidden disabled dir="ltr" title="$speed" aria-label="$speed"></select>
      <span id="speedNotice" hidden role="status">${escape(s.listeningVideoSpeedUnavailable)}</span>
      <select id="variant" hidden aria-label="${escape(s.videoQuality)}" title="${escape(s.videoQuality)}">
        <option value="">${escape(s.videoAutomatic)}</option>
      </select>
      <select id="language" hidden aria-label="${escape(s.videoAudioTrack)}" title="${escape(s.videoAudioTrack)}"></select>
      <button id="aspectFit" class="icon" aria-label="$fitContain" title="$fitContain"
        data-contain="$fitContain" data-cover="$fitCover" data-fill="$fitFill">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M19 12h-2v3h-3v2h5v-5zM7 9h3V7H5v5h2V9zm14-6H3a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h18a2 2 0 0 0 2-2V5a2 2 0 0 0-2-2zm0 16H3V5h18v14z"/></svg>
      </button>
      <button id="captions" class="icon" hidden aria-label="${escape(s.videoCaptions)}" title="${escape(s.videoCaptions)}">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path fill-rule="evenodd" d="M2 4h20v16H2zm2 2v12h16V6zm2 3h5v2H8v2h3v2H6zm7 0h5v2h-3v2h3v2h-5z"/></svg>
      </button>
      <button id="options" class="icon" hidden aria-label="${escape(s.videoRemoteControls)}" title="${escape(s.videoRemoteControls)}">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 6h9V4h2v2h7v2h-7v2h-2V8H3zm0 10h4v-2h2v2h12v2H9v2H7v-2H3z"/></svg>
      </button>
      <button id="fullscreen" class="icon" hidden aria-label="${escape(s.playerFullscreen)}" title="${escape(s.playerFullscreen)}">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 4h6v2H6v4H4zm10 0h6v6h-2V6h-4zM4 14h2v4h4v2H4zm16 0v6h-6v-2h4v-4z"/></svg>
      </button>
      <button id="collapse" class="icon" hidden aria-label="${escape(s.videoCollapse)}" title="${escape(s.videoCollapse)}">
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M8 4h2v6H4V8h4zm6 0h2v4h4v2h-6zM4 14h6v6H8v-4H4zm10 0h6v2h-4v4h-2z"/></svg>
      </button>
    </div>
  </div>
  <div id="files" ${local ? '' : 'hidden'}>
    <button id="browse" class="icon" title="$choose" aria-label="$choose">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M10 4H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-8l-2-2zM4 8h16v10H4V8z" fill-rule="evenodd"/></svg>
    </button>
    <button id="prev" hidden class="icon" aria-label="$previous" title="$previous">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 5h2v14H6zm3 7 11 7V5z"/></svg>
    </button>
    <span id="fileName" dir="auto"></span>
    <button id="queueToggle" hidden aria-controls="queuePanel" aria-expanded="false" title="$queue">
      <bdi id="queueCount" dir="ltr"></bdi><span id="queueName" dir="auto"></span>
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 10l5 5 5-5z"/></svg>
    </button>
    <button id="next" hidden class="icon" aria-label="$next" title="$next">
      <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m4 5 11 7-11 7zm12 0h2v14h-2z"/></svg>
    </button>
  </div>
</nav>
<section id="queuePanel" hidden aria-label="$queue">
  <div id="queueInfo" aria-live="polite" aria-atomic="true">
    <div>${escape(s.listeningQueuePlaying)} · <bdi id="queueCurrent"></bdi></div>
    <div>${escape(s.listeningQueueNext)} · <bdi id="queueNext"></bdi></div>
  </div>
  <button id="queueDone">${escape(s.done)}</button>
  <input id="queueSearch" type="search" maxlength="100" autocomplete="off" spellcheck="false"
    aria-label="${escape(s.listeningQueueSearch)}" placeholder="${escape(s.listeningQueueSearch)}">
  <select id="queue" aria-label="$queue" data-empty="${escape(s.noMatchesFound)}"
    data-resume="${escape(s.offlineMediaResumeAt('@time@'))}"></select>
  <div id="queueActions">
    <button id="queueMove">${escape(s.listeningQueueMoveNext)}</button>
    <button id="queueRestart" hidden>${escape(s.listeningQueuePlayFromStart)}</button>
    <button id="queuePlay" class="primary">${escape(s.play)}</button>
  </div>
</section>
</footer>
${!local && hlsLibrary.isNotEmpty ? '<script>\n$hlsLibrary\n</script>' : ''}
<script>$adaptiveDecoder
$hlsDecoder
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
  const queuePanel = byId('queuePanel'), queueToggle = byId('queueToggle');
  const search = byId('queueSearch'), nextLabel = byId('next').title;
  const speed = byId('speed');
  const speedNotice = byId('speedNotice');
  const repeatTools = byId('repeatTools'), markPoint = byId('markPoint');
  const repeatStatus = byId('repeatStatus'), clearPoint = byId('clearRepeat');
  let pointA = null, pointB = null;
  const scrub = byId('position');
  const toggle = byId('toggle');
  const episodeAction = byId('episodeAction');
  const nextEpisode = byId('nextEpisode');
  const skipSection = byId('skipSection');
  let sections = [], sectionSequence = -1, shownSection = null, pressedSection = null;
  let nextEpisodeLabel = '';
  const mute = byId('mute');
  const volume = byId('volume');
  const remote = document.body.dataset.stream;
  const localSeek = !remote && document.body.dataset.seekable === 'true' &&
    document.body.dataset.live === 'false';
  const embedded = window.parent !== window;
  const address = /^http:\/\/127\.0\.0\.1:\d{1,5}\/[0-9a-f]{64}$/;
  let files = [], index = 0, objectURL = '', current = '';
  let resume = null, rate = 1, generation = 0;
  let speedReady = false, encrypted = false;
  let adaptive = null, playback = null, pending = null, accepted = null, deadline;
  let lastQualityRequest = 0;
  let preferred = {audio:'', quality:''};
  let onStage = true, interactive = true, busy = false;
  let viewReady = false;
  let fileId = 0, picking = null, editing = null, highlighted = '', canAdvance = false;
  let intendedPlay = false;
  let sleepId = 0, sleepAt = 0, pausedForSleep = 0;
  // The host schedules the deadline. A suspended host can wake after the
  // decoder, so also check the same instant before automatic continuation.
  function sleepDue() {
    if (!sleepAt || Date.now() < sleepAt) return false;
    command({action:'pause', value:sleepId});
    return true;
  }
  let scrubbing = false, lastPosition = 0, lastVolume = 1;
  let restoreTrack = null, trackTimer, recovering = false;
  let fallbackRestore = null;
  let track = null, rows = [], incoming = null, visible = true, translated = false;
  let captionTrack = 0, incomingTrack = 0, lastCue = -1;
  let captionItem = 0, lastTrack = 0, lastDisplay = 0;
  let translations = [], staged = null, rollbackText = null, lastSwap = 0;
  let bilingual = false, delay = 0, refreshAt = Infinity, windowStart = -Infinity;
  const activeCues = new Set();
  const captionBand = byId('captionBand');
  let captionInset = 0;

  function notify(name, value) {
    if (embedded) {
      window.parent.postMessage('omnira.' + name + (value == null ? '' : ':' + value), '*');
    } else if (window.flutter_inappwebview && name === 'action') {
      window.flutter_inappwebview.callHandler('omniraVideoAction', value);
    } else if (window.flutter_inappwebview && name === 'item') {
      window.flutter_inappwebview.callHandler('omniraVideoItem');
    } else if (window.flutter_inappwebview && name === 'text') {
      window.flutter_inappwebview.callHandler('omniraVideoText', value);
    } else if (window.flutter_inappwebview && name === 'status') {
      window.flutter_inappwebview.callHandler('omniraVideoStatus', value);
    } else if (window.flutter_inappwebview && name === 'seek') {
      window.flutter_inappwebview.callHandler('omniraVideoSeek', value);
    } else if (window.flutter_inappwebview && name === 'progress') {
      window.flutter_inappwebview.callHandler('omniraVideoProgress', value);
    }
  }

  // Keep the high-frequency media clock inside the decoder. Only send a
  // coarse position or an explicit user/lifecycle event to Flutter.
  let canReport = document.body.dataset.progress === 'true' && address.test(remote);
  let playingGeneration = -1, nextReport = 0, seekTimer = null, lastReport = '';
  let holdingHistory = false, soughtAfterPlaying = false, seekFlush = 0;
  function cancelSeekFlush() {
    if (seekFlush) notify('progress', JSON.stringify([0, 0, 0, 0, seekFlush]));
    seekFlush = 0;
  }
  function cancelSeekReport() {
    clearTimeout(seekTimer);
    seekTimer = null;
  }
  function progress(request = 0) {
    cancelSeekReport();
    const eligible = canReport && playingGeneration === generation &&
      playback?.seekable && !playback.live && !pending && !accepted && !restoreTrack &&
      !recovering && !resume && !video.error && video.currentSrc === current;
    // The host already bounds the flush. Wait for the decoder's actual
    // position rather than acknowledging a seek that hasn't landed yet.
    if (request && video.seeking && eligible) {
      seekFlush = request;
      return;
    }
    const duration = Math.round(video.duration * 1000);
    const position = Math.round(video.currentTime * 1000);
    if (eligible && !video.seeking &&
        duration > 0 && duration <= 0xffffffff && position >= 0 && position <= duration &&
        (position > 0 || soughtAfterPlaying || video.ended)) {
      const sample = [playback.sequence, position, duration, video.ended ? 1 : 0];
      const stamp = sample.join(':');
      nextReport = performance.now() + 15000;
      if (stamp !== lastReport) {
        lastReport = stamp;
        notify('progress', JSON.stringify([...sample, request]));
        return;
      }
    }
    if (request) notify('progress', JSON.stringify([0, 0, 0, 0, request]));
  }
  function rememberPlaying() {
    if (!canReport || pending || accepted || restoreTrack || recovering || resume ||
        video.currentSrc !== current ||
        !playback?.seekable || playback.live || video.error || video.paused) return;
    if (playingGeneration !== generation) {
      playingGeneration = generation;
      nextReport = performance.now() + 15000;
    }
  }
  if (address.test(remote)) {
    video.addEventListener('playing', rememberPlaying);
    video.addEventListener('timeupdate', () => {
      if (canReport && playingGeneration === generation && !video.paused && !video.seeking &&
          seekTimer === null && performance.now() >= nextReport) progress();
    });
    video.addEventListener('seeking', cancelSeekReport);
    video.addEventListener('seeked', () => {
      if (video.seeking || playingGeneration !== generation || pending || resume) return;
      soughtAfterPlaying = true;
      if (!canReport) return;
      if (seekFlush) {
        const request = seekFlush;
        seekFlush = 0;
        progress(request);
        return;
      }
      cancelSeekReport();
      seekTimer = setTimeout(() => progress(), 400);
    });
    video.addEventListener('pause', () => progress());
    video.addEventListener('ended', () => progress());
  }

  function label(button, text) {
    if (button.title === text) return;
    button.title = text;
    button.setAttribute('aria-label', text);
  }
  function canAdvanceEpisode() {
    return nextEpisodeLabel && remote && playback && !playback.live && !files.length &&
      current && video.currentSrc === current && video.ended && !video.seeking &&
      !video.error && byId('notice').hidden && !resume && !pending && !restoreTrack &&
      !accepted && !recovering && !busy && interactive && onStage && !document.hidden;
  }
  function updateEpisode() {
    updateSkip();
    const show = !!canAdvanceEpisode();
    if (show === !episodeAction.hidden) return;
    if (!show && document.activeElement === nextEpisode && interactive && onStage) {
      (toggle.disabled ? video : toggle).focus({preventScroll:true});
    }
    episodeAction.hidden = !show;
    if (show && !byId('tools').contains(document.activeElement)) {
      byId('tools').scrollTop = 0;
    }
  }
  nextEpisode.onclick = () => {
    if (canAdvanceEpisode()) notify('action', 'nextEpisode');
  };
  for (const event of ['play','ended','seeking','seeked','emptied','error']) {
    video.addEventListener(event, updateEpisode);
  }
  document.addEventListener('visibilitychange', updateEpisode);
  function transport() {
    const paused = video.paused || video.ended;
    label(toggle, video.ended ? toggle.dataset.replay :
      paused ? toggle.dataset.play : toggle.dataset.pause);
    byId('playIcon').setAttribute('d', paused ? 'M7 4v16l13-8z' : 'M6 4h4v16H6zm8 0h4v16h-4z');
    const silent = video.muted || video.volume === 0;
    label(mute, silent ? mute.dataset.off : mute.dataset.on);
    byId('sound').style.display = silent ? 'none' : '';
    byId('silent').style.display = silent ? '' : 'none';
    volume.value = silent ? 0 : Math.round(video.volume * 100);
    if (video.volume > 0) lastVolume = video.volume;
  }
  const two = new Intl.NumberFormat(document.documentElement.lang, {
    minimumIntegerDigits: 2, useGrouping: false,
  });
  function clock(value) {
    const seconds = Math.max(0, Math.floor(value));
    const hours = Math.floor(seconds / 3600);
    return (hours > 0 ? two.format(hours) + ':' : '') +
      two.format(Math.floor(seconds / 60) % 60) + ':' + two.format(seconds % 60);
  }
  function bounds() {
    if (playback?.seekable === false || pending || accepted || recovering || resume || restoreTrack ||
        video.error || video.readyState < 1) return null;
    if (playback?.live) {
      if (!video.seekable.length) return null;
      const last = video.seekable.length - 1;
      return [video.seekable.start(last), video.seekable.end(last)];
    }
    if (Number.isFinite(video.duration) && video.duration > 0) return [0, video.duration];
    return null;
  }
  let clockStamp = '';
  function timeline() {
    updateSkip();
    if (scrubbing) return;
    const range = bounds();
    const at = Number.isFinite(video.currentTime) ? video.currentTime : 0;
    // The final timeupdate before an error can report zero with only
    // metadata left. Explicit seeks update lastPosition in goTo().
    if (video.currentSrc === current && video.readyState >= 1 &&
        (video.readyState >= 2 || at > 0) && byId('notice').hidden &&
        Number.isFinite(video.currentTime) && !video.error && !pending && !resume &&
        !video.seeking && !restoreTrack && !adaptive?.restoring?.()) lastPosition = at;
    const stamp = [Math.floor(at), range?.[0], range?.[1], !!playback?.live].join('/');
    if (clockStamp === stamp) return;
    clockStamp = stamp;
    const enabled = !!range && range[1] > range[0];
    byId('back').disabled = byId('forward').disabled = scrub.disabled = !enabled;
    byId('live').hidden = !playback?.live;
    byId('end').hidden = !!playback?.live || !enabled;
    scrub.hidden = !enabled;
    byId('time').textContent = clock(at);
    if (enabled) {
      scrub.min = String(range[0]);
      scrub.max = String(range[1]);
      scrub.value = String(at);
      paintPosition();
      byId('end').textContent = clock(range[1]);
      scrub.setAttribute('aria-valuetext', clock(at));
    }
  }
  function goTo(seconds) {
    const range = bounds();
    if (!range || !Number.isFinite(seconds)) return;
    if (files[index]) files[index].position = 0;
    const next = Math.max(range[0], Math.min(range[1], seconds));
    if (outsideRepeat(next)) clearRepeat();
    video.currentTime = next;
    lastPosition = next;
    clockStamp = '';
    timeline();
  }

  // Only a picked Blob is known to be local for the entire interval.
  // Ticketed playback supplies neither a lease deadline nor a local-only flag.
  function repeatable(start, end) {
    if (!repeatTools || !objectURL || video.currentSrc !== objectURL ||
        current !== objectURL || video.controls || video.error || encrypted ||
        video.mediaKeys || !onStage || document.hidden || !bounds()) return false;
    if (start !== null && (!Number.isFinite(start) || !Number.isFinite(end) ||
        end >= video.duration || end < start + 1)) return false;
    const ranges = video.seekable;
    for (let i = 0; i < ranges.length; i++) {
      if (start === null) {
        if (ranges.start(i) + 1 < Math.min(ranges.end(i), video.duration)) return true;
      } else if (ranges.start(i) <= start && end <= ranges.end(i)) return true;
    }
    return false;
  }
  function outsideRepeat(at) {
    return pointA !== null && (at < pointA || (pointB !== null && at >= pointB));
  }
  function renderRepeat(hint = false) {
    const start = pointA === null;
    const active = pointB !== null;
    label(markPoint, start ? markPoint.dataset.start : markPoint.dataset.end);
    markPoint.querySelector('span').textContent = start ? 'A–B' : 'B';
    markPoint.hidden = active;
    clearPoint.hidden = start;
    const range = start ? '' : '\u2066A ' + clock(pointA) +
      (active ? ' → B ' + clock(pointB) : '') + '\u2069';
    repeatStatus.textContent = [active ? repeatStatus.dataset.active : '', range,
      hint ? repeatStatus.dataset.hint : ''].filter(Boolean).join(' · ');
  }
  function clearRepeat() {
    if (pointA === null) return;
    pointA = pointB = null;
    renderRepeat();
  }
  function syncRepeat() {
    if (!repeatTools) return;
    if (pointA !== null && !repeatable(pointA, pointB ?? pointA + 1)) clearRepeat();
    const available = repeatable(null, null);
    if (repeatTools.hidden === available) repeatTools.hidden = !available;
    const disabled = video.seeking || busy || !interactive;
    if (markPoint.disabled !== disabled) markPoint.disabled = disabled;
  }
  function repeatAtEnd() {
    if (pointB === null || video.currentTime < pointB || video.seeking ||
        (video.paused && !video.ended) || scrubbing || drag || sleepDue()) return;
    if (!repeatable(pointA, pointB)) return clearRepeat();
    // An ordinary seek keeps playing. A late timeupdate can arrive after
    // EOF has paused the decoder. Only the still-playing queue may restart.
    const ended = video.ended;
    if (ended && (!canAdvance || !queueActive())) return;
    try {
      goTo(pointA);
      if (ended) play();
    } catch (_) { clearRepeat(); }
  }
  if (repeatTools) {
    renderRepeat();
    markPoint.onclick = () => {
      if (pointB !== null || !canTapSeek() || video.seeking || drag || sleepDue()) return;
      cancelGesture();
      const at = Math.floor(video.currentTime * 1000) / 1000;
      if (pointA === null) {
        if (!repeatable(at, at + 1)) return renderRepeat(true);
        pointA = at;
      } else {
        if (!repeatable(pointA, at)) return renderRepeat(true);
        pointB = at;
        try { goTo(pointA); } catch (_) { return clearRepeat(); }
      }
      renderRepeat();
      if (pointB !== null) clearPoint.focus({preventScroll:true});
    };
    clearPoint.onclick = () => {
      clearRepeat();
      markPoint.focus({preventScroll:true});
    };
    video.addEventListener('timeupdate', repeatAtEnd);
    video.addEventListener('playing', repeatAtEnd);
    video.addEventListener('seeking', () => {
      if (outsideRepeat(Math.round(video.currentTime * 1000) / 1000)) clearRepeat();
      markPoint.disabled = true;
    });
    for (const event of ['canplay','durationchange','progress','seeked','emptied','error']) {
      video.addEventListener(event, syncRepeat);
    }
    document.addEventListener('visibilitychange', syncRepeat);
  }
  function togglePlay() {
    if (!current || !onStage || !interactive || document.hidden || toggle.disabled) return;
    if (resume?.play || adaptive?.willPlay?.()) return command({action:'pause'});
    if (video.paused || video.ended) {
      if (!video.error) play();
    } else command({action:'pause'});
  }
  function paintPosition() {
    const min = Number(scrub.min), max = Number(scrub.max);
    const span = max - min;
    const progress = span > 0 ? (scrub.valueAsNumber - min) / span : 0;
    scrub.style.setProperty('--played', (100 * Math.max(0, Math.min(1, progress))) + '%');
    let buf = progress;
    if (span > 0 && video.buffered && video.buffered.length) {
      const now = scrub.valueAsNumber;
      for (let i = 0; i < video.buffered.length; i++) {
        if (video.buffered.start(i) <= now + 0.5 && video.buffered.end(i) >= now) {
          buf = (video.buffered.end(i) - min) / span;
          break;
        }
      }
    }
    scrub.style.setProperty('--buffered', (100 * Math.max(progress, Math.min(1, buf))) + '%');
  }
  const meterOsd = byId('meterOsd'), meterFill = byId('meterFill');
  const meterValue = byId('meterValue'), meterPath = byId('meterPath');
  const modeToast = byId('modeToast'), lockBtn = byId('lockBtn');
  const unlockPill = byId('unlockPill'), aspectFit = byId('aspectFit');
  const sunIcon = 'M12 7a5 5 0 1 0 0 10 5 5 0 0 0 0-10zm0-5h1v3h-2V2h1zm0 17h1v3h-2v-3h1zM4.2 5.6l1.4-1.4 2.1 2.1-1.4 1.4-2.1-2.1zm12.1 12.1 1.4-1.4 2.1 2.1-1.4 1.4-2.1-2.1zM2 11h3v2H2v-2zm17 0h3v2h-3v-2zM4.2 18.4l2.1-2.1 1.4 1.4-2.1 2.1-1.4-1.4zm12.1-12.1 2.1-2.1 1.4 1.4-2.1 2.1-1.4-1.4z';
  const volIcon = 'M3 9v6h4l5 5V4L7 9H3zm13.5 3a4.5 4.5 0 0 0-2.5-4v8a4.5 4.5 0 0 0 2.5-4zM14 3.2v2.1a7 7 0 0 1 0 13.4v2.1a9 9 0 0 0 0-17.6z';
  let locked = false, hudTimer, toastTimer, meterTimer, unlockTimer;
  let brightness = 1, fitIndex = 0;
  const fitModes = ['contain', 'cover', 'fill'];
  function showToast(text) {
    clearTimeout(toastTimer);
    modeToast.textContent = text;
    modeToast.hidden = false;
    toastTimer = setTimeout(() => { modeToast.hidden = true; }, 1100);
  }
  function showMeter(kind, fraction) {
    clearTimeout(meterTimer);
    const pct = Math.round(Math.max(0, Math.min(1, fraction)) * 100);
    meterOsd.dataset.side = kind === 'brightness' ? 'right' : 'left';
    meterPath.setAttribute('d', kind === 'brightness' ? sunIcon : volIcon);
    meterFill.style.height = pct + '%';
    meterValue.textContent = pct + '%';
    meterOsd.hidden = false;
    meterTimer = setTimeout(() => { meterOsd.hidden = true; }, 700);
  }
  function scheduleHudHide() {
    clearTimeout(hudTimer);
    if (locked || video.paused || video.ended || scrubbing || editing ||
        !byId('notice').hidden || !current) return;
    hudTimer = setTimeout(() => {
      if (!locked && !video.paused && !video.ended && !scrubbing && !editing &&
          byId('notice').hidden) {
        document.body.classList.add('hud-hidden');
      }
    }, 3400);
  }
  function showHud() {
    if (locked) return flashUnlock();
    document.body.classList.remove('hud-hidden');
    scheduleHudHide();
  }
  function toggleHud() {
    if (locked) return flashUnlock();
    if (document.body.classList.contains('hud-hidden')) showHud();
    else if (!video.paused && !video.ended && !editing && byId('notice').hidden) {
      clearTimeout(hudTimer);
      document.body.classList.add('hud-hidden');
    } else showHud();
  }
  function flashUnlock() {
    clearTimeout(unlockTimer);
    unlockPill.hidden = false;
    unlockTimer = setTimeout(() => { if (locked) unlockPill.hidden = true; }, 2600);
  }
  function setLocked(next) {
    locked = next;
    document.body.classList.toggle('mx-locked', locked);
    clearTimeout(hudTimer);
    clearTimeout(unlockTimer);
    if (locked) {
      cancelGesture();
      document.body.classList.add('hud-hidden');
      showToast(lockBtn.dataset.locked);
      flashUnlock();
    } else {
      unlockPill.hidden = true;
      showHud();
      showToast(lockBtn.dataset.unlocked);
    }
  }
  lockBtn.onclick = () => setLocked(true);
  unlockPill.onclick = () => setLocked(false);
  aspectFit.onclick = () => {
    fitIndex = (fitIndex + 1) % fitModes.length;
    const mode = fitModes[fitIndex];
    video.dataset.fit = mode;
    const text = aspectFit.dataset[mode] || mode;
    label(aspectFit, text);
    showToast(text);
    showHud();
  };
  byId('tools').addEventListener('pointerdown', showHud, true);
  byId('centerHud').addEventListener('pointerdown', showHud, true);
  let lastMouseMove = 0;
  document.addEventListener('pointermove', event => {
    if (event.pointerType === 'mouse' && !locked && current) {
      const now = performance.now();
      if (now - lastMouseMove > 250) {
        lastMouseMove = now;
        showHud();
      }
    }
  }, {passive:true});
  video.addEventListener('progress', paintPosition);
  video.addEventListener('play', scheduleHudHide);
  video.addEventListener('pause', showHud);
  video.addEventListener('ended', showHud);
  scrub.oninput = () => {
    paintPosition();
    scrubbing = true;
    clearTimeout(hudTimer);
    updateSkip();
    const preview = clock(Number(scrub.value));
    byId('time').textContent = preview;
    scrub.setAttribute('aria-valuetext', preview);
  };
  scrub.onchange = () => {
    scrubbing = false;
    goTo(Number(scrub.value));
    scheduleHudHide();
  };
  scrub.onblur = scrub.onpointercancel = () => {
    scrubbing = false;
    clockStamp = '';
    timeline();
    scheduleHudHide();
  };
  toggle.onclick = () => { togglePlay(); showHud(); };
  // Preview locally while dragging. Commit one seek on release, never one per move.
  const previewTime = byId('seekPreview');
  let drag = null, suppressTap = false;
  let taps = null, tapTimer, hintTimer;
  const tapWindow = 300;
  function canTapSeek() {
    return current && video.currentSrc === current && !video.controls &&
      interactive && onStage && !busy && !document.hidden && !scrubbing &&
      !playback?.live && !adaptive?.restoring?.() && byId('notice').hidden && !!bounds();
  }
  // Use the decoder clock, including while paused. Never enable reporting
  // to discover a marker, and never infer an end from the next chapter.
  function currentSection() {
    if (!sections.length || !remote || !playback?.seekable ||
        playback.sequence !== sectionSequence || video.seeking || video.ended ||
        video.readyState < 2 || encrypted || video.mediaKeys || !canTapSeek()) return null;
    const now = video.currentTime;
    if (!Number.isFinite(now)) return null;
    let active = null;
    for (const section of sections) {
      if (now < section[1] / 1000 || now >= section[2] / 1000) continue;
      if (active) return null; // Overlapping spans have no unique target.
      active = section;
    }
    if (!active) return null;
    const end = active[2] / 1000;
    if (end > video.duration) return null;
    const ranges = video.seekable;
    for (let i = 0; i < ranges.length; i++) {
      if (ranges.start(i) <= end && end <= ranges.end(i)) return active;
    }
    return null;
  }
  function updateSkip() {
    const section = currentSection();
    if (section === shownSection) return;
    shownSection = section;
    if (section) {
      skipSection.querySelector('span').textContent = skipSection.dataset[section[0]];
    } else if (document.activeElement === skipSection && interactive && onStage) {
      video.focus({preventScroll:true});
    }
    skipSection.hidden = !section;
  }
  function pressSkip() {
    pressedSection = {section:shownSection, generation};
  }
  skipSection.onpointerdown = pressSkip;
  skipSection.onpointercancel = () => { pressedSection = null; };
  skipSection.onkeydown = event => {
    if (event.key !== 'Enter' && event.key !== ' ') return;
    if (event.repeat) event.preventDefault();
    else pressSkip();
  };
  skipSection.onclick = () => {
    const section = currentSection();
    const pressed = pressedSection;
    pressedSection = null;
    if (drag || !section || section !== shownSection ||
        (pressed && (pressed.section !== section || pressed.generation !== generation))) {
      return updateSkip();
    }
    cancelGesture();
    goTo(section[2] / 1000);
  };
  function clearTaps() {
    clearTimeout(tapTimer);
    clearTimeout(hintTimer);
    taps = null;
    if (previewTime.dataset.side) {
      delete previewTime.dataset.side;
      previewTime.hidden = true;
    }
  }
  function cancelDrag() {
    if (drag) suppressTap = true;
    drag = null;
    if (!previewTime.dataset.side) previewTime.hidden = true;
  }
  function cancelGesture() {
    cancelDrag();
    clearTaps();
  }
  // The timeline and transport run left to right in every locale. A short
  // burst previews one destination and commits one seek, even while paused.
  function sideTap(touch) {
    suppressTap = true;
    if (!taps) {
      taps = {side:touch.side, x:touch.x, y:touch.y, paused:video.paused,
        generation, delta:0};
    } else {
      taps.delta += 10 * touch.side;
      const target = Math.max(0, Math.min(video.duration, video.currentTime + taps.delta));
      previewTime.dataset.side = touch.side < 0 ? 'left' : 'right';
      previewTime.textContent = (touch.side < 0 ? '−' : '+') +
        clock(Math.round(Math.abs(target - video.currentTime)));
      previewTime.hidden = false;
    }
    taps.at = performance.now();
    tapTimer = setTimeout(() => {
      const batch = taps;
      if (!batch || generation !== batch.generation || !canTapSeek() ||
          performance.now() - batch.at > 2 * tapWindow) return clearTaps();
      taps = null;
      if (batch.delta) {
        seek(batch.delta);
        hintTimer = setTimeout(clearTaps, 360);
      } else {
        toggleHud();
      }
    }, tapWindow);
  }
  document.addEventListener('pointerdown', event => {
    if (event.target !== video || !event.isPrimary || event.pointerType !== 'touch') {
      cancelGesture();
    }
  }, true);
  document.addEventListener('click', event => {
    if (event.target !== video) cancelGesture();
  }, true);
  video.onpointerdown = event => {
    if (!event.isPrimary) return;
    if (locked) {
      suppressTap = true;
      flashUnlock();
      return;
    }
    cancelDrag();
    suppressTap = false;
    if (event.pointerType !== 'touch' || video.controls || busy || scrubbing ||
        !interactive || !onStage || document.hidden) return cancelGesture();
    const rect = video.getBoundingClientRect();
    const x = (event.clientX - rect.left) / Math.max(1, rect.width);
    const side = !canTapSeek() ? 0 : x < 1/3 ? -1 : x > 2/3 ? 1 : 0;
    if (taps && side === taps.side && performance.now() - taps.at <= tapWindow &&
        Math.hypot(event.clientX - taps.x, event.clientY - taps.y) <= 56) {
      clearTimeout(tapTimer);
    } else clearTaps();
    drag = {id:event.pointerId, x:event.clientX, y:event.clientY,
      side, half:x < .5 ? 'left' : 'right', axis:null,
      at:performance.now(), width:Math.max(1,rect.width), height:Math.max(1,rect.height),
      start:video.currentTime, startVol:video.muted ? 0 : video.volume,
      startBright:brightness, generation};
  };
  video.onpointermove = event => {
    if (!drag || event.pointerId !== drag.id) return;
    const dx = event.clientX - drag.x;
    const dy = event.clientY - drag.y;
    if (!drag.axis) {
      if (Math.hypot(dx, dy) < 14) return;
      clearTaps();
      suppressTap = true;
      drag.axis = Math.abs(dy) > Math.abs(dx) ? 'y' : 'x';
    }
    if (drag.axis === 'y') {
      const delta = -dy / Math.max(140, drag.height * .65);
      if (drag.half === 'left') {
        brightness = Math.max(.25, Math.min(1, drag.startBright + delta * .75));
        document.documentElement.style.setProperty('--bright', brightness.toFixed(3));
        showMeter('brightness', (brightness - .25) / .75);
      } else {
        const nextVol = Math.max(0, Math.min(1, drag.startVol + delta));
        video.volume = nextVol;
        video.muted = nextVol === 0;
        showMeter('volume', nextVol);
      }
      return;
    }
    const range = bounds();
    if (!range || generation !== drag.generation) return cancelDrag();
    const seconds = dx / drag.width * Math.min(90, range[1] - range[0]);
    drag.target = Math.max(range[0], Math.min(range[1], drag.start + seconds));
    const deltaSec = Math.round(drag.target - drag.start);
    const sign = deltaSec >= 0 ? '+' : '−';
    previewTime.textContent = clock(drag.target) + ' (' + sign + clock(Math.abs(deltaSec)) + ')';
    previewTime.hidden = false;
  };
  video.onpointercancel = cancelGesture;
  video.onpointerup = event => {
    if (!drag || event.pointerId !== drag.id) return;
    const touch = drag;
    drag = null;
    if (generation !== touch.generation || busy || !interactive || !onStage ||
        document.hidden || video.controls) {
      suppressTap = true;
      previewTime.hidden = true;
      return clearTaps();
    }
    if (touch.axis === 'y') {
      return;
    }
    if (suppressTap) {
      previewTime.hidden = true;
      if (Number.isFinite(touch.target)) goTo(touch.target);
    } else if (touch.side) {
      if (performance.now() - touch.at <= tapWindow && canTapSeek() &&
          Math.hypot(event.clientX - touch.x, event.clientY - touch.y) < 14) {
        sideTap(touch);
      } else {
        suppressTap = true;
        clearTaps();
      }
    } else if (performance.now() - touch.at <= tapWindow &&
        Math.hypot(event.clientX - touch.x, event.clientY - touch.y) < 14) {
      suppressTap = true;
      toggleHud();
    }
  };
  video.onclick = event => {
    if (locked) {
      flashUnlock();
      suppressTap = false;
      return;
    }
    const accessibleClick = event.detail === 0 && event.pointerType !== 'touch';
    if (!video.controls && !busy && (!suppressTap || accessibleClick)) {
      clearTaps();
      togglePlay();
      showHud();
    }
    suppressTap = false;
  };
  for (const event of ['blur','pagehide','resize','keydown']) {
    window.addEventListener(event, cancelGesture);
  }
  document.addEventListener('visibilitychange', cancelGesture);
  document.addEventListener('fullscreenchange', cancelGesture);
  for (const event of ['webkitbeginfullscreen','contextmenu','ended','error','emptied']) {
    video.addEventListener(event, cancelGesture);
  }
  mute.onclick = () => {
    if (video.volume === 0) {
      video.volume = lastVolume;
      video.muted = false;
    } else video.muted = !video.muted;
  };
  volume.oninput = () => {
    video.volume = Number(volume.value) / 100;
    video.muted = video.volume === 0;
  };
  const fullscreen = byId('fullscreen');
  fullscreen.hidden = !(document.fullscreenEnabled && video.requestFullscreen) &&
    !video.webkitEnterFullscreen;
  fullscreen.onclick = async () => {
    if (playback?.seekable === false) return;
    // Native controls stay available in native fullscreen and as a fallback
    // before this document is initialized. Inline there is one control set.
    video.controls = true;
    syncRepeat();
    updateSkip();
    try {
      if (document.fullscreenEnabled && video.requestFullscreen) await video.requestFullscreen();
      else video.webkitEnterFullscreen();
    } catch (_) { video.controls = false; updateSkip(); syncRepeat(); }
  };
  document.addEventListener('fullscreenchange', () => {
    video.controls = document.fullscreenElement === video;
    renderCaptions();
    updateSkip();
    syncRepeat();
  });
  video.addEventListener('webkitbeginfullscreen', renderCaptions);
  video.addEventListener('webkitendfullscreen', () => {
    video.controls = false;
    renderCaptions();
    updateSkip();
    syncRepeat();
  });
  byId('collapse').onclick = () => notify('action', 'back');
  byId('options').onclick = () => notify('action', 'options');
  byId('captions').onclick = () => notify('action', 'captions');
  for (const event of ['play','pause','ended','volumechange']) {
    video.addEventListener(event, transport);
  }
  video.addEventListener('play', sleepDue);
  video.addEventListener('playing', () => {
    if (sleepDue() || video.paused) return;
    canAdvance = !!objectURL && video.currentSrc === current &&
      interactive && onStage && !document.hidden && !video.paused;
    if (!onStage || document.hidden) command({action:'pause'});
    else intendedPlay = true;
  });
  video.addEventListener('pause', () => {
    if (!video.error && !pending && !resume && !restoreTrack) intendedPlay = false;
  });
  for (const event of ['timeupdate','durationchange','canplay','seeked','emptied']) {
    video.addEventListener(event, timeline);
  }
  video.controls = false;
  transport();
  timeline();

  function afterTime(time) {
    let lo = 0, hi = rows.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (rows[mid].start <= time) lo = mid + 1;
      else hi = mid;
    }
    return lo;
  }
  function publishCue(index) {
    // A tentative decoder may seek through zero or roll back. Only a
    // settled position should move the transcript or prioritize translation.
    if (pending || accepted || restoreTrack || recovering || resume ||
        video.seeking || video.error || !current || video.currentSrc !== current) return;
    if (index === lastCue || !rows[index]) return;
    lastCue = index;
    notify('seek', index);
  }
  function publishPosition() {
    if (rows.length) publishCue(Math.max(0, afterTime(video.currentTime * 1000 - delay) - 1));
  }

  function caption(value) {
    return value.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  function line(row) {
    const text = translated && translations[row.index];
    if (!text) return row.text;
    return bilingual ? row.text + '\n' + text : text;
  }

  // Only the active layer participates in cue rendering. Staging never
  // touches VTTCues, the playhead, the timing offset or the current mode.
  function beginTranslation(value) {
    if (!Number.isSafeInteger(value.id) || value.id <= lastSwap) return;
    lastSwap = value.id;
    staged = null;
    if (!captionTrack || value.track !== captionTrack || value.count !== rows.length ||
        !Number.isInteger(value.completed) || value.completed <= 0 ||
        value.completed > rows.length || !Number.isInteger(value.units) ||
        value.units < value.completed || value.units > 2097152) return;
    staged = {id:value.id, track:captionTrack, remaining:value.completed,
      units:value.units, lines:new Array(rows.length)};
  }

  function stageTranslation([id, start, lines]) {
    const draft = staged;
    if (!draft || id !== draft.id) return;
    if (!Array.isArray(lines) || !lines.length || lines.length > 12 ||
        lines.length > draft.remaining || !Number.isInteger(start) ||
        start < 0 || start + lines.length > rows.length) {
      staged = null;
      return;
    }
    for (const text of lines) {
      if (typeof text !== 'string' || !text.length || text.length > draft.units ||
          draft.lines[start] !== undefined) {
        staged = null;
        return;
      }
      draft.lines[start++] = caption(text);
      draft.units -= text.length;
      draft.remaining--;
    }
  }

  function installTranslation(layer) {
    translations = layer.lines;
    translated = layer.translated;
    bilingual = layer.bilingual;
    refreshCueText();
  }

  function refreshCueText() {
    // One synchronous paint for the currently materialized cue window.
    // Future windows read the same array without walking the entire film.
    for (const row of activeCues) {
      const text = line(row);
      if (row.cue && row.cue.text !== text) row.cue.text = text;
    }
    renderCaptions();
  }

  // Native WebVTT cannot see Flutter's floating controls. Keep the same
  // timed track running while the deck is up and lift only its active text.
  function renderCaptions() {
    const lift = visible && captionInset > 0 && !video.controls &&
      !video.webkitDisplayingFullscreen && typeof window.VTTCue?.prototype.getCueAsHTML === 'function';
    if (track && rows.length) {
      const mode = visible && !lift ? 'showing' : 'hidden';
      if (track.mode !== mode) track.mode = mode;
    }
    const lines = [];
    const active = lift ? track?.activeCues : null;
    if (active) {
      for (let i = 0; i < active.length; i++) {
        const cue = active[i];
        if (rows[Number(cue.id)]?.cue === cue) {
          lines.push(cue.getCueAsHTML().textContent);
        }
      }
    }
    const text = lines.join('\n');
    const span = captionBand.firstElementChild;
    if (span.textContent !== text) span.textContent = text;
    captionBand.hidden = !text;
  }

  function abortTranslation(id) {
    if (staged?.id === id) staged = null;
    if (rollbackText?.id !== id) return;
    const previous = rollbackText;
    rollbackText = null;
    installTranslation(previous);
  }

  function commitTranslation({id, bilingual:both}) {
    const draft = staged;
    if (!draft || draft.id !== id || draft.track !== captionTrack ||
        draft.remaining !== 0 || draft.units !== 0 || typeof both !== 'boolean') {
      if (draft?.id === id) staged = null;
      notify('text', 'swap:' + id + ':failed');
      return;
    }
    staged = null;
    rollbackText = {id, lines:translations, translated, bilingual};
    try {
      installTranslation({lines:draft.lines, translated:true, bilingual:both});
      notify('text', 'swap:' + id + ':ok');
    } catch (_) {
      abortTranslation(id);
      notify('text', 'swap:' + id + ':failed');
    }
  }

  function apply(row) {
    const start = Math.max(0, row.start + delay) / 1000;
    const end = (row.end + delay) / 1000;
    if (end <= start) {
      if (row.cue && row.cue.track === track) track.removeCue(row.cue);
      row.cue = null;
      activeCues.delete(row);
      return;
    }
    const text = line(row);
    // Reloading a resource can drop the native cues but retain its TextTrack.
    if (row.cue && row.cue.track !== track) row.cue = null;
    if (!row.cue) {
      row.cue = new VTTCue(start, end, text);
      row.cue.id = String(row.index);
      track.addCue(row.cue);
      activeCues.add(row);
    } else {
      if (row.cue.startTime !== start) row.cue.startTime = start;
      if (row.cue.endTime !== end) row.cue.endTime = end;
      if (row.cue.text !== text) row.cue.text = text;
    }
  }

  function redraw() {
    if (!track || !rows.length) return;
    // Keep timed text in its compact representation. Only active and nearby
    // lines need native cue objects. Prefix end times retain overlapping lines
    // that started before the current scene, including after a backward seek.
    const time = video.currentTime * 1000 - delay;
    const next = afterTime(time);
    let first = next;
    while (first && rows[first - 1].through > time) first--;
    const end = Math.min(rows.length, next + 96);
    windowStart = time;
    refreshAt = end < rows.length ? rows[end - 24].start : Infinity;
    for (const row of activeCues) {
      if (row.index >= first && row.index < end && row.end > time) continue;
      if (row.cue && row.cue.track === track) track.removeCue(row.cue);
      row.cue = null;
      activeCues.delete(row);
    }
    for (let i = first; i < end; i++) {
      if (rows[i].end > time) apply(rows[i]);
    }
    renderCaptions();
  }

  video.addEventListener('timeupdate', () => {
    if (!rows.length || video.seeking || resume || pending) return;
    const time = video.currentTime * 1000 - delay;
    if (time < windowStart || time >= refreshAt) redraw();
  });

  function ensureTrack() {
    if (track && Array.from(video.textTracks).includes(track)) return;
    if (track) track.oncuechange = null;
    for (const row of activeCues) row.cue = null;
    activeCues.clear();
    track = video.addTextTrack('subtitles', document.title);
    track.oncuechange = event => {
      if (event.target !== track) return;
      renderCaptions();
      const cue = track.activeCues && track.activeCues[0];
      if (cue && cue.id !== '' && rows[Number(cue.id)]?.cue === cue) {
        publishCue(Number(cue.id));
      }
    };
  }

  function clearTrack() {
    incoming = null;
    captionTrack = incomingTrack = 0;
    lastCue = -1;
    staged = rollbackText = null;
    translations = [];
    if (track) {
      track.mode = 'disabled';
      for (const row of activeCues) {
        if (row.cue && row.cue.track === track) track.removeCue(row.cue);
      }
    }
    activeCues.clear();
    rows = [];
    renderCaptions();
    translated = bilingual = false;
    visible = true;
    delay = 0;
  }

  function textTracks() {
    const native = video.textTracks, result = [];
    for (let i = 0; i < native.length && result.length < 32; i++) {
      const item = native[i];
      if (item !== track && (item.kind === 'subtitles' || item.kind === 'captions')) {
        result.push(item);
      }
    }
    return result;
  }

  let pendingTrack = 0;
  let readingTrack = null;
  function releaseEmbedded() {
    const read = readingTrack;
    readingTrack = null;
    if (read && read.generation === generation && read.selected.mode === 'hidden') {
      read.selected.mode = rows.length || !visible ? 'disabled' : read.previous;
    }
  }
  function embeddedChanged(event) {
    const native = event.track;
    if (!native || native === track || !['subtitles','captions'].includes(native.kind)) return;
    if (event.type === 'removetrack' && native === readingTrack?.selected) releaseEmbedded();
    if (event.type === 'addtrack' && native !== readingTrack?.selected &&
        (rows.length || !visible)) native.mode = 'disabled';
    // Only signal the change. The foreground sheet requests bounded labels
    // through the existing reader, without interrupting a cue transfer.
    notify('text', 'tracks:' + captionItem + ':' + (playback?.sequence ?? 0));
  }
  video.textTracks?.addEventListener?.('addtrack', embeddedChanged);
  video.textTracks?.addEventListener?.('removetrack', embeddedChanged);
  async function embeddedRequest(value) {
    const {id, slot} = value;
    if (value.item !== captionItem || value.sequence !== (playback?.sequence ?? 0)) {
      notify('text', id + ':invalid');
      return;
    }
    if (!Number.isSafeInteger(id) || id <= pendingTrack) return;
    releaseEmbedded();
    pendingTrack = id;
    const rev = generation;
    const publish = body => notify('text', id + ':' + body);
    if (slot === -2) {
        const millis = seconds => Number.isFinite(seconds) && seconds > 0 &&
          seconds <= 0xffffffff / 1000 ? Math.round(seconds * 1000) : 0;
        publish(JSON.stringify([millis(video.currentTime), millis(video.duration)]));
      publish('end');
      return;
    }
    const list = textTracks();
    if (slot === -1 || slot === -3) {
      const name = t => slot === -3 ? t.language || t.label : t.label || t.language;
      publish(JSON.stringify(list.map(t => (name(t) || '').slice(0, 128))));
      publish('end');
      return;
    }
    const selected = list[slot];
    if (!selected) { publish('invalid'); return; }
    readingTrack = {selected, previous:selected.mode, generation};
    const reading = () => generation === rev && pendingTrack === id &&
      readingTrack?.selected === selected;
    try {
      selected.mode = 'hidden';
      for (let i=0; i<10 && (!selected.cues || !selected.cues.length); i++) {
        if (!reading()) throw Error();
        await new Promise(resolve => setTimeout(resolve, 75));
      }
      const cues = selected.cues;
      if (!reading() || !cues || !cues.length || cues.length > 6000) throw Error();
      const count = cues.length;
      let budget = 2097152;
      for (let i=0; i<count; i+=64) {
        if (i) await new Promise(resolve => setTimeout(resolve, 0));
        if (!reading() || cues.length !== count) throw Error();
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
      }
      // A removed track may retain its cue list. Never commit those rows
      // for another track that has since taken the same slot.
      if (!reading() || cues.length !== count || textTracks()[slot] !== selected) throw Error();
      publish('end');
    } catch (_) {
      if (pendingTrack === id) publish('invalid');
    } finally {
      if (pendingTrack === id) releaseEmbedded();
    }
  }

  function command(message) {
    const value = message.value;
    switch (message.action) {
      case 'view':
        interactive = value.active === true;
        onStage = value.onStage === true;
        busy = value.busy === true;
        // A startup error can precede the native handler. The first view
        // command is the decoder owner's ready signal on both transports.
        if (!viewReady) {
          viewReady = true;
          if (!byId('notice').hidden) reportFailure();
        }
        const guide = value.sections;
        if (guide && Number.isInteger(guide.sequence) && guide.sequence >= sectionSequence &&
            guide.sequence <= 0xffffffff && Array.isArray(guide.spans)) {
          sectionSequence = guide.sequence;
          sections = guide.spans.length > 256 ? [] : guide.spans.filter(row =>
            Array.isArray(row) && row.length === 3 &&
            (row[0] === 'intro' || row[0] === 'recap' || row[0] === 'outro') &&
            Number.isInteger(row[1]) && Number.isInteger(row[2]) &&
            row[1] >= 0 && row[1] < row[2] && row[2] <= 0xffffffff);
        }
        const episodeLabel = typeof value.nextEpisodeLabel === 'string'
          ? value.nextEpisodeLabel.trim() : '';
        if (nextEpisodeLabel !== episodeLabel) {
          nextEpisodeLabel = episodeLabel;
          nextEpisode.querySelector('span').textContent = episodeLabel;
          nextEpisode.title = episodeLabel;
        }
        document.body.inert = !interactive;
        syncRepeat();
        if (!interactive || !onStage || busy || value.theater === byId('collapse').hidden) {
          cancelGesture();
        }
        if (value.theater && byId('collapse').hidden) byId('tools').scrollTop = 0;
        byId('collapse').hidden = !value.theater;
        byId('options').hidden = !value.theater || !value.options;
        byId('captions').hidden = !value.theater;
        byId('captions').setAttribute('aria-pressed', String(value.captions === true));
        byId('options').disabled = byId('captions').disabled = busy;
        updateSelectors();
        if (!onStage) {
          forgetQueuePositions();
          command({action:'pause'});
        }
        const wasReporting = canReport;
        canReport = value.progress === true && address.test(remote);
        holdingHistory = !canReport && !!playback && value.pendingHistory === playback.sequence;
        if (!canReport) {
          cancelSeekReport();
          cancelSeekFlush();
          // A replacement may be paused while its history revision opens.
          // Preserve eligibility only for that acknowledged sequence.
          if (!holdingHistory) {
            playingGeneration = -1;
            soughtAfterPlaying = false;
          }
          lastReport = '';
        } else {
          rememberPlaying();
          if (!wasReporting && soughtAfterPlaying) progress();
        }
        sleepDue();
        emitHud(true);
        break;
      case 'sleep':
        if (Array.isArray(value) && Number.isSafeInteger(value[0]) &&
            value[0] > sleepId && Number.isSafeInteger(value[1]) && value[1] >= 0) {
          sleepId = value[0];
          sleepAt = value[1];
          sleepDue();
        }
        break;
      case 'toggle':
        cancelGesture();
        if (flutterUi) {
          if (!current && !remote) {
            byId('browse').onclick?.();
            break;
          }
          if (!current || !onStage || document.hidden || toggle.disabled) break;
          if (!video.paused && !video.ended) {
            command({action:'pause'});
          } else if (!video.error) {
            if (resume) resume.play = true;
            intendedPlay = true;
            waitingState = video.readyState < 3;
            play(true);
          }
          emitHud(true);
        } else if (!video.controls) {
          togglePlay();
        }
        break;
      case 'seekBy':
        cancelGesture();
        if ((flutterUi || interactive) && onStage && !document.hidden && !video.controls &&
            Number.isFinite(value)) {
          seek(value / 1000);
          emitHud(true);
        }
        break;
      case 'play':
        cancelGesture();
        if ((playback || (flutterUi && current)) && !pending && onStage) {
          if (resume) resume.play = true;
          intendedPlay = true;
          waitingState = video.readyState < 3;
          play(flutterUi);
          emitHud(true);
        }
        break;
      case 'retryRedirect':
        if (playback && playback.sequence === value && !accepted && !recovering &&
            !document.hidden && !byId('notice').hidden && !byId('retry').hidden) {
          byId('retry').onclick();
        }
        break;
      case 'pause':
        if (value != null) {
          if (!Number.isSafeInteger(value) || value <= 0 || value < sleepId) return;
          if (pausedForSleep === value) {
            notify('text', 'sleep:' + value + ':paused');
            return;
          }
          sleepId = value;
          sleepAt = 0;
          clearRepeat();
        }
        cancelGesture();
        intendedPlay = false;
        canAdvance = false;
        if (picking) picking.play = false;
        if (resume) resume.play = false;
        adaptive?.pause?.();
        if (pending) pending.restore.play = false;
        if (accepted) accepted.play = false;
        if (restoreTrack) restoreTrack.play = false;
        if (fallbackRestore) fallbackRestore.play = false;
        try {
          video.pause();
        } finally {
          if (value != null) {
            const paused = video.paused && !adaptive?.willPlay?.();
            if (paused) pausedForSleep = value;
            notify('text', 'sleep:' + value + (paused ? ':paused' : ':failed'));
          }
        }
        if (canReport) progress();
        emitHud(true);
        break;
      case 'flush':
        if (Number.isInteger(value) && value > 0 && value <= 0xffffffff) progress(value);
        break;
      case 'seek':
        cancelGesture();
        if (Number.isFinite(value)) goTo(value / 1000);
        emitHud(true);
        break;
      case 'setVolume':
        if (Number.isFinite(value)) {
          const nextVol = Math.max(0, Math.min(100, Number(value))) / 100;
          video.volume = nextVol;
          video.muted = nextVol === 0;
          emitHud(true);
        }
        break;
      case 'setMuted':
        if (typeof value === 'boolean') {
          if (!value && video.volume === 0) video.volume = lastVolume || 1;
          video.muted = value;
          emitHud(true);
        }
        break;
      case 'setSpeed':
        if (Number.isFinite(value) && supportsSpeed() && !speedLocked()) {
          applyRate(Number(value));
          emitHud(true);
        }
        break;
      case 'setFit':
        if (value === 'contain' || value === 'cover' || value === 'fill') {
          video.dataset.fit = value;
          fitIndex = fitModes.indexOf(value);
        }
        break;
      case 'setBrightness':
        if (Number.isFinite(value)) {
          brightness = Math.max(.25, Math.min(1, Number(value)));
          document.documentElement.style.setProperty('--bright', brightness.toFixed(3));
        }
        break;
      case 'selectQuality':
      case 'selectAudio': {
        const el = byId(message.action === 'selectAudio' ? 'language' : 'variant');
        if (typeof value === 'string' && !el.hidden && !el.disabled &&
            !video.error && byId('notice').hidden && video.currentSrc === current &&
            interactive && onStage && !busy && !pending && !document.hidden &&
            Array.from(el.options).filter(o => o.value === value).length === 1) {
          el.value = value;
          el.onchange?.();
          emitHud(true);
        }
        break;
      }
      case 'retry':
        byId('retry').onclick?.();
        emitHud(true);
        break;
      case 'stepFile':
        if (queueActive() && Number.isInteger(value)) {
          const next = files[index + value];
          if (next) select(next);
          emitHud(true);
        }
        break;
      case 'openFiles':
        byId('browse').onclick?.();
        break;
      case 'quality':
        if (playback && value && address.test(value.ticket) &&
            Number.isInteger(value.sequence) && value.sequence > lastQualityRequest &&
            value.sequence <= 0xffffffff) {
          lastQualityRequest = value.sequence;
          // A rejected backup starts restoring the original stream. The next
          // approved backup can reuse that exact snapshot during recovery.
          // Never take timing from the partial load or a different episode.
          const fallback = value.fallback === true;
          const continuing = fallback && recovering && fallbackRestore?.source === playback;
          if ((fallback && value.previous !== playback.sequence) ||
              pending || restoreTrack || accepted || !onStage || !interactive ||
              document.hidden || (!continuing &&
                (recovering || (resume && !video.error && byId('notice').hidden)))) {
            notify('status', -value.sequence);
            break;
          }
          const previous = continuing ? fallbackRestore : snapshot();
          if (continuing) {
            clearTimeout(trackTimer);
            recovering = false;
            fallbackRestore = null;
          }
          pending = {sequence:value.sequence, restore:previous, fallback};
          deadline = setTimeout(() => {
            if (pending?.sequence === value.sequence) status(false);
          }, 20000);
          // Track IDs are local to a manifest. Only the same edition can
          // reuse them. Other servers can match an unambiguous hint.
          const preference = value.keepTrack ? previous.preference :
            {...previous.preference, audio:'', audioIdentity:null, quality:''};
          openStream(value, value.seekable === false ? 0 : previous.position, previous.play,
            preference);
        }
        break;
      case 'cancelQuality':
        if (Number.isInteger(value) && value > lastQualityRequest && value <= 0xffffffff) {
          lastQualityRequest = value;
        }
        if (pending && pending.sequence === value) status(false);
        else if (accepted && playback?.sequence === value) rollback(accepted);
        break;
      case 'commitQuality':
        if (accepted && playback?.sequence === value) {
          accepted = null;
          updateSelectors();
          timeline();
          rememberPlaying();
          // A decoding error can land between the first frame and commit.
          if (!byId('notice').hidden) reportFailure();
          publishPosition();
        }
        break;
      case 'embedded':
        embeddedRequest(value);
        break;
      case 'captionInset':
        if (!flutterUi || !Number.isFinite(value) || value < 0 || value >= 1) return;
        captionInset = value;
        captionBand.style.bottom = (value * 100) + '%';
        renderCaptions();
        break;
      case 'captionStyle': {
        if (!Array.isArray(value) || value.length !== 2) return;
        const [size, contrast] = value;
        const {captionSizes, captionContrasts} = document.body.dataset;
        if (!Number.isInteger(size) || size < 0 || !(size < Number(captionSizes)) ||
            !Number.isInteger(contrast) || contrast < 0 || !(contrast < Number(captionContrasts))) return;
        video.dataset.captionSize = String(size);
        video.dataset.captionContrast = String(contrast);
        break;
      }
      case 'reset':
        if (value.item !== captionItem || value.track <= lastTrack) return;
        lastTrack = value.track;
        clearTrack();
        break;
      case 'append': {
        // Stage chunks off the active text track, then swap once. Choosing
        // long subtitles should not blank the previous scene between calls.
        if (value.item !== captionItem) return;
        if (value.first) {
          if (value.track <= lastTrack) return;
          lastTrack = value.track;
          incoming = [];
          incomingTrack = value.track;
          staged = rollbackText = null;
        }
        if (!incoming || value.track !== incomingTrack) return;
        for (const [start, end, text] of value.rows) {
          const through = Math.max(incoming.length ? incoming[incoming.length-1].through : 0, end);
          incoming.push({start, end, through, index: incoming.length, text: caption(text), cue: null});
        }
        if (value.last) {
          const complete = incoming;
          clearTrack();
          captionTrack = value.track;
          rows = complete;
          for (const native of textTracks()) native.mode = 'disabled';
          ensureTrack();
          redraw();
          publishPosition();
        }
        break;
      }
      case 'beginTranslation': beginTranslation(value); break;
      case 'stageTranslation': stageTranslation(value); break;
      case 'commitTranslation': commitTranslation(value); break;
      case 'abortTranslation': abortTranslation(value); break;
      case 'confirmTranslation':
        if (rollbackText?.id === value) rollbackText = null;
        break;
      case 'clearTranslations':
        if (value !== captionTrack) return;
        staged = rollbackText = null;
        translations = [];
        if (translated) refreshCueText();
        break;
      case 'translated':
        if (!captionTrack || value[0] !== captionTrack || staged) return;
        value[2].forEach((text, i) => {
          const row = rows[value[1] + i];
          if (!row) return;
          translations[row.index] = caption(text);
          if (translated && row.cue) apply(row);
        });
        break;
      case 'display': {
        if (value.item !== captionItem || value.track !== captionTrack ||
            value.sequence <= lastDisplay) return;
        lastDisplay = value.sequence;
        const timing = delay !== value.delay;
        const wording = translated !== value.translated || bilingual !== value.bilingual;
        translated = value.translated;
        bilingual = value.bilingual;
        delay = value.delay;
        visible = value.visible;
        if (!visible) {
          for (const native of textTracks()) native.mode = 'disabled';
        }
        // Only timing changes move the cue window. Reuse the materialized
        // cues when switching original, translated and bilingual text.
        if (timing) redraw();
        else if (wording) refreshCueText();
        else renderCaptions();
        if (timing || wording) publishPosition();
        break;
      }
    }
  }

  window.omniraMedia = command;
  if (embedded) {
    window.addEventListener('message', event => {
      if (event.source !== window.parent || typeof event.data !== 'string') return;
      try { command(JSON.parse(event.data)); } catch (_) {}
    });
  }

  function alertUser(tooMany) {
    waitingState = false;
    byId('notice').hidden = false;
    document.body.classList.remove('hud-hidden');
    clearTimeout(hudTimer);
    updateEpisode();
    byId('limit').hidden = !tooMany;
    byId('format').hidden = tooMany;
    byId('retry').hidden = tooMany || !current;
    byId('retry').disabled = busy || !!pending || !!restoreTrack;
    emitHud(true);
  }

  function play(fromUser = false) {
    if (sleepDue() || !onStage || document.hidden) return;
    intendedPlay = true;
    if (video.readyState < 3 && !video.error) {
      waitingState = true;
      emitHud(true);
    }
    const request = video.play();
    if (request) {
      request.catch(err => {
        if (fromUser && err && err.name === 'NotAllowedError' &&
            !video.muted && !video.error) {
          video.muted = true;
          const mutedRequest = video.play();
          if (mutedRequest) {
            mutedRequest.catch(() => {
              waitingState = false;
              emitHud(true);
            });
          }
        } else {
          waitingState = false;
        }
        emitHud(true);
      });
    }
  }

  function decoderPosition() {
    if (video.error || !byId('notice').hidden || video.readyState < 1 ||
        video.currentSrc !== current || !Number.isFinite(video.currentTime) ||
        (video.readyState < 2 && video.currentTime === 0)) return lastPosition;
    return video.currentTime;
  }

  function snapshot() {
    const position = adaptive?.position?.() ?? resume?.position ?? decoderPosition();
    const intended = !video.paused || !!resume?.play || !!adaptive?.willPlay?.() ||
      (!!video.error && intendedPlay);
    const preference = {...preferred};
    if (adaptive) {
      const actual = adaptive.preference();
      preference.audio = actual.audio;
      preference.audioIdentity = actual.audioIdentity;
      preference.quality = actual.quality;
      // A replacement may lack the requested language or resolution.
      // Keep that intent for later switches without labelling it active.
      preference.audioHint = preferred.audioHint || actual.audioHint;
      preference.qualityHint = preferred.qualityHint || actual.qualityHint;
    }
    return {source:playback, preference, position, rate, play:intended && onStage,
      reporting:playingGeneration === generation};
  }

  // Selectors reflect the request. Report what is actually playing separately,
  // since a previous quality can still occupy several buffered fragments.
  const rendition = byId('rendition'), playingTracks = byId('playingTracks');
  function showRendition() {
    if (!current || video.currentSrc !== current || video.readyState < 2 ||
        video.error || resume || pending || accepted || restoreTrack || recovering ||
        video.seeking || adaptive?.restoring?.() || !byId('notice').hidden) {
      rendition.hidden = true;
      return;
    }
    const active = adaptive?.currentChoice();
    const quality = video.videoHeight > 0 ? video.videoHeight + 'p' : active?.quality;
    let audio = active?.audio;
    if (!adaptive && video.audioTracks) {
      const tracks = Array.from(video.audioTracks).filter(item => item.enabled);
      if (tracks.length === 1) audio = tracks[0].label || tracks[0].language;
    }
    const description = [quality, audio].filter(Boolean).join(' · ');
    if (playingTracks.textContent !== description) playingTracks.textContent = description;
    rendition.hidden = !description;
  }
  video.addEventListener('resize', showRendition);

  function updateSelectors() {
    const changing = !!pending || !!accepted || !!restoreTrack || recovering;
    byId('retry').disabled = busy || changing;
    byId('variant').disabled = byId('language').disabled = busy || changing;
    toggle.disabled = changing;
    speed.disabled = !speedReady || speedLocked();
    fullscreen.disabled = changing || playback?.seekable === false;
    byId('stage').setAttribute('aria-busy', String(changing));
    showRendition();
    updateEpisode();
    emitHud(true);
  }

  function rollback(previous, fallback = false) {
    accepted = null;
    recovering = true;
    fallbackRestore = fallback ? previous : null;
    rate = previous.rate;
    openStream(previous.source, previous.position, previous.play, previous.preference);
    const restored = generation;
    trackTimer = setTimeout(() => {
      if (recovering && generation === restored) failure();
    }, 20000);
    if (previous.reporting && (canReport || holdingHistory)) playingGeneration = generation;
  }

  function status(ok) {
    if (!pending) return;
    const seq = pending.sequence;
    const restore = pending.restore;
    const fallback = pending.fallback;
    pending = null;
    clearTimeout(deadline);
    if (ok) {
      accepted = restore;
      if (restore.reporting && (canReport || holdingHistory)) playingGeneration = generation;
    } else rollback(restore, fallback);
    updateSelectors();
    timeline();
    notify('status', ok ? seq : -seq);
  }

  function ready() {
    if (resume || video.currentSrc !== current || video.error || video.seeking ||
        video.readyState < 2 || adaptive?.restoring?.()) return;
    if (pending) status(true);
    if (restoreTrack || recovering) {
      clearTimeout(trackTimer);
      if (restoreTrack?.reporting && (canReport || holdingHistory)) playingGeneration = generation;
      restoreTrack = null;
      recovering = false;
      fallbackRestore = null;
      updateSelectors();
      timeline();
      rememberPlaying();
      publishPosition();
    }
    showRendition();
  }

  function reportFailure() {
    if (!playback || !viewReady || pending || accepted) return;
    // Zero is reserved for the initial stream. Quality acknowledgements
    // already use both signs of the request number on the status channel.
    if (playback.sequence === 0) notify('status', 0);
    else notify('text', 'failure:' + playback.sequence);
  }

  function failure() {
    if (files[index]) {
      files[index].position = lastPosition = 0;
      if (resume) resume.position = 0;
    }
    playingGeneration = -1;
    cancelSeekReport();
    cancelSeekFlush();
    if (pending) status(false);
    else if (restoreTrack) {
      const previous = restoreTrack;
      clearTimeout(trackTimer);
      restoreTrack = null;
      rollback(previous);
      notify('action', 'trackFailed');
    } else {
      recovering = false;
      fallbackRestore = null;
      clearTimeout(trackTimer);
      const firstFailure = byId('notice').hidden;
      alertUser(false);
      updateSelectors();
      if (firstFailure) reportFailure();
    }
  }

  function openStream(source, position, shouldPlay, preference) {
    if (!source || !address.test(source.ticket)) return;
    if (preference) {
      preferred = preference;
    } else if (source.ticket !== playback?.ticket) {
      preferred = {audio:'', quality:''};
    }
    playback = source;
    const suffix = source.format === 'hls' ? '.m3u8' : source.format === 'dash' ? '.mpd' : '';
    // Chromium can report native HLS support yet expose no rendition picker.
    // Prefer the bundled decoder for on-demand HLS when MediaSource works.
    // Keep native HLS on devices without MSE and for native live playback.
    let decoder = null;
    if (suffix && typeof MediaSource !== 'undefined') {
      if (source.format === 'hls' && !source.live &&
          typeof Hls !== 'undefined' && Hls.isSupported()) {
        decoder = ticketHls;
      } else if (source.format !== 'hls' || !video.canPlayType('application/vnd.apple.mpegurl')) {
        decoder = adaptiveDecoder;
      }
    }
    updateSelectors();
    load(source.ticket + '/video' + suffix, position, shouldPlay && onStage, decoder);
  }

  function load(url, position, shouldPlay, decoder) {
    clearRepeat();
    if (repeatTools) repeatTools.hidden = true;
    if (sleepDue()) shouldPlay = false;
    releaseEmbedded();
    const rev = ++generation;
    cancelGesture();
    cancelSeekReport();
    cancelSeekFlush();
    soughtAfterPlaying = false;
    scrubbing = canAdvance = false;
    clockStamp = '';
    lastPosition = position;
    intendedPlay = shouldPlay;
    rendition.hidden = true;
    byId('notice').hidden = true;
    byId('variant').hidden = byId('language').hidden = true;
    video.pause();
    // Let a new decoder start at its own default. Restore the session
    // choice only once this resource is known to support on-demand playback.
    speedReady = encrypted = false;
    speed.hidden = speed.disabled = speedNotice.hidden = true;
    for (const option of speed.options) option.disabled = false;
    if (adaptive) {
      adaptive.close();
      adaptive = null;
    }
    if (decoder) {
      try {
        adaptive = decoder(video, playback.ticket,
          () => { if (rev === generation) failure(); }, position, shouldPlay, preferred,
          () => { if (rev === generation) { ready(); timeline(); } },
          !!restoreTrack, quality => {
            if (rev !== generation) return;
            preferred = {...preferred, quality};
            notify('action', 'trackFailed');
          });
      } catch (_) {
        failure();
        return;
      }
    }
    current = adaptive ? adaptive.address : url;
    resume = {position, play: shouldPlay && onStage && !document.hidden, generation};
    waitingState = true;
    if (!adaptive?.attached) {
      video.src = current;
      video.load();
    }
    timeline();
    if (!adaptive && position === 0 && resume.play) {
      resume.play = false;
      play();
    }
    emitHud(true);
  }

  function changeTrack(audioChange = false) {
    if (!adaptive || !playback || pending || accepted || recovering || restoreTrack ||
        resume || busy || !interactive || !onStage || document.hidden) return;
    cancelGesture();
    const selection = {audio:byId('language').value, quality:byId('variant').value,
      audioIdentity:byId('language').selectedOptions[0]?.audioIdentity || null,
      audioHint:audioChange ? null : preferred.audioHint,
      qualityHint:audioChange ? preferred.qualityHint : null};
    if (adaptive.choose(selection)) {
      preferred = selection;
      updateSkip();
      return;
    }
    // Alternate audio or a new codec may require a new decoder. Retain the
    // original track and play intent until the first usable frame arrives.
    restoreTrack = snapshot();
    const snapshotToRestore = restoreTrack;
    trackTimer = setTimeout(() => {
      if (restoreTrack === snapshotToRestore) failure();
    }, 20000);
    openStream(playback, restoreTrack.position, restoreTrack.play, selection);
  }
  byId('variant').onchange = () => changeTrack();
  // Track events can arrive after the browser has already reordered its
  // AudioTrackList. Bind the rendered option to its track, never its position.
  const nativeAudio = new WeakMap();
  const nativeAudioLabel = (row, i) => row.label || row.language || String(i + 1);
  function enableAudio(tracks, selected) {
    const previous = tracks.filter(row => row.enabled);
    try {
      selected.enabled = true;
      if (!selected.enabled) throw Error();
      for (const row of previous) if (row !== selected) row.enabled = false;
      if (!selected.enabled || tracks.some(row => row !== selected && row.enabled)) throw Error();
      return true;
    } catch (_) {
      for (const row of previous) {
        try { row.enabled = true; } catch (_) {}
      }
      if (selected && !previous.includes(selected) && previous.some(row => row.enabled)) {
        try { selected.enabled = false; } catch (_) {}
      }
      notify('action', 'trackFailed');
      return false;
    }
  }

  byId('language').onchange = () => {
    if (adaptive) changeTrack(true);
    else if (video.audioTracks && video.currentSrc === current &&
        !busy && !pending && !accepted && !recovering &&
        !resume && interactive && onStage && !document.hidden) {
      const tracks = Array.from(video.audioTracks);
      const selector = byId('language');
      const selected = nativeAudio.get(selector.options[selector.selectedIndex]);
      if (!tracks.includes(selected)) {
        notify('action', 'trackFailed');
      } else if (enableAudio(tracks, selected)) {
        const unique = tracks.filter(row => row.language === selected.language &&
          row.label === selected.label).length === 1;
        preferred = {...preferred, audio:'', audioIdentity:null,
          audioHint:unique ? {language:selected.language, label:selected.label} : null};
      }
      syncAudio();
    }
  };

  function syncAudio() {
    if (adaptive || !video.audioTracks || video.currentSrc !== current) return;
    const tracks = Array.from(video.audioTracks);
    const selector = byId('language');
    if (selector.options.length !== tracks.length ||
        tracks.some((track, i) => nativeAudio.get(selector.options[i]) !== track ||
          selector.options[i].textContent !== nativeAudioLabel(track, i))) {
      selector.options.length = 0;
      tracks.forEach((row, i) => {
        const option = new Option(nativeAudioLabel(row, i), i);
        nativeAudio.set(option, row);
        selector.add(option);
      });
    }
    selector.hidden = tracks.length < 2;
    selector.selectedIndex = tracks.filter(row => row.enabled).length === 1
      ? tracks.findIndex(row => row.enabled) : -1;
    showRendition();
    // A paused element has no later timeupdate to publish late audio tracks.
    emitHud(true);
  }

  function nativeTracks(restore = false) {
    if (adaptive || !video.audioTracks || video.currentSrc !== current) return;
    const selected = preferred.audioHint;
    if (restore && selected && (selected.language || selected.label)) {
      const tracks = Array.from(video.audioTracks);
      const matches = tracks.filter(item =>
        (item.language || '') === (selected.language || '') &&
        (item.label || '') === (selected.label || ''));
      if (matches.length === 1 && !matches[0].enabled) enableAudio(tracks, matches[0]);
    }
    syncAudio();
  }
  if (video.audioTracks) {
    video.audioTracks.addEventListener('addtrack', () => nativeTracks(!resume && video.readyState >= 1));
    video.audioTracks.addEventListener('removetrack', () => nativeTracks());
    video.audioTracks.addEventListener('change', syncAudio);
  }
  function restoreMetadata() {
    if (!resume || video.currentSrc !== current || generation !== resume.generation ||
        video.readyState < 1 || video.error) return;
    nativeTracks(true);
    if (!adaptive || adaptive.attached) {
      if (!remote && files[index]?.position) {
        restoreFilePosition();
      } else if (playback?.seekable !== false && Number.isFinite(resume.position) && resume.position > 0) {
        let target = resume.position;
        if (Number.isFinite(video.duration) && video.duration > 0) {
          target = Math.min(target, Math.max(0, video.duration - .2));
        } else if (playback?.live) {
          const last = video.seekable.length - 1;
          target = last < 0 ? null : Math.max(video.seekable.start(last),
            Math.min(video.seekable.end(last), target));
        }
        // Progressive files can expose duration after loadedmetadata. Keep
        // the requested time even when the duration cannot yet clamp it.
        resume.retrySeek = false;
        if (target !== null) {
          try {
            video.currentTime = target;
            if (!playback?.live && target > .2 && !video.seeking && video.currentTime === 0) {
              throw Error();
            }
          } catch (_) {
            // A swap and its rollback already have a bounded decoder deadline.
            // Never confirm a replacement at zero after a rejected seek.
            if ((pending || recovering) && video.readyState < 3) {
              resume.retrySeek = true;
              return;
            }
            failure();
            return;
          }
        }
      }
      if (resume.play) play();
    }
    resume = null;
    syncSpeed();
    if (track && rows.length) {
      for (const native of textTracks()) native.mode = 'disabled';
      ensureTrack();
      redraw();
      publishPosition();
    }
    timeline();
    ready();
  }
  video.addEventListener('loadedmetadata', restoreMetadata);
  for (const event of ['durationchange','loadeddata','canplay']) {
    video.addEventListener(event, () => {
      if (resume?.retrySeek) restoreMetadata();
    });
  }
  for (const event of ['canplay','loadeddata','seeked','playing']) video.addEventListener(event, ready);
  video.addEventListener('error', () => {
    if (current && video.error && video.currentSrc === current) failure();
  });
  video.addEventListener('seeked', () => {
    syncSpeed(true);
    redraw();
    publishPosition();
  });
  video.addEventListener('ended', () => {
    if (video.ended && video.currentSrc === objectURL && files[index] && pointB === null) {
      files[index].position = 0;
    }
    if (sleepDue() || !canAdvance || !video.ended || video.currentSrc !== objectURL) return;
    if (pointB !== null) return repeatAtEnd();
    canAdvance = false;
    if (queueActive() && !editing && !picking) select(files[index + 1], true);
  });

  // Only entries in this pick own a cursor. Neither names nor the order of
  // the queue identify a file, and a replacement pick always starts empty.
  function fileSeekable(at) {
    if (!localSeek || !objectURL || current !== objectURL || video.currentSrc !== current ||
        video.error || encrypted || video.mediaKeys || !Number.isFinite(video.duration) ||
        !Number.isFinite(at) || at <= 0 || at >= video.duration) return false;
    const ranges = video.seekable;
    for (let i = 0; i < ranges.length; i++) {
      if (ranges.start(i) <= at && at < ranges.end(i)) return true;
    }
    return false;
  }
  function saveFilePosition() {
    const entry = files[index];
    if (!entry || files.length < 2 || resume || entry.position ||
        video.currentSrc !== objectURL) return;
    const at = video.seeking ? lastPosition : video.currentTime;
    entry.position = !video.ended && fileSeekable(at) ? at : 0;
  }
  function restoreFilePosition() {
    const entry = files[index];
    if (!entry?.position || video.currentSrc !== objectURL) return;
    // Some decoders expose ranges only after the first frame is available.
    const at = entry.position;
    const available = fileSeekable(at);
    if (!available && video.readyState < 3 && !video.error && !video.seeking) return;
    entry.position = 0;
    if (!video.seeking && available) {
      try {
        video.currentTime = at;
        lastPosition = at;
        return;
      } catch (_) {}
    }
    lastPosition = 0;
  }
  function forgetQueuePositions() {
    if (!files.length) return;
    for (const entry of files) entry.position = 0;
    if (editing) closeQueue();
  }
  if (localSeek) {
    video.addEventListener('loadeddata', restoreFilePosition);
    video.addEventListener('canplay', restoreFilePosition);
  }

  function queueActive() {
    return !remote && interactive && onStage && !busy && !document.hidden;
  }
  function describeQueue() {
    const multiple = files.length > 1, active = files[index], next = files[index + 1];
    const count = (index + 1).toLocaleString(document.documentElement.lang) +
      '/' + files.length.toLocaleString(document.documentElement.lang);
    byId('fileName').hidden = multiple;
    byId('fileName').textContent = active.title;
    byId('prev').hidden = byId('next').hidden = queueToggle.hidden = !multiple;
    byId('prev').disabled = index === 0;
    byId('next').disabled = !next;
    label(byId('next'), next ? nextLabel + ' · ' + next.title : nextLabel);
    byId('queueCount').textContent = count;
    byId('queueName').textContent = active.title;
    byId('queueCurrent').textContent = count + ' · ' + active.title;
    byId('queueNext').parentElement.hidden = !next;
    byId('queueNext').textContent = next?.title || '';
    label(queueToggle, queue.getAttribute('aria-label') + ' · ' + count + ' · ' + active.title);
  }
  function select(entry, start = !video.paused || !!resume?.play) {
    const number = files.indexOf(entry);
    if (number < 0) return;
    saveFilePosition();
    picking = null;
    const focused = document.activeElement;
    const previous = objectURL;
    preferred = {audio:'', quality:''};
    index = number;
    describeQueue();
    if ((focused === byId('prev') || focused === byId('next')) && focused.disabled) {
      queueToggle.focus();
    }
    clearTrack();
    ++captionItem;
    notify('item');
    objectURL = URL.createObjectURL(entry.file);
    // Keep play() in the original user gesture. The file's deferred seek
    // never issues play, even if the user pauses before metadata arrives.
    load(objectURL, 0, start);
    if (previous) URL.revokeObjectURL(previous);
  }

  function seek(seconds) {
    goTo(video.currentTime + seconds);
  }

  const rates = [.5, .75, 1, 1.25, 1.5, 1.75, 2];
  const speedLabel = value => value.toLocaleString(document.documentElement.lang) + '×';
  for (const value of rates) {
    speed.add(new Option(speedLabel(value), value, value === 1, value === 1));
  }
  function supportsSpeed() {
    return current && video.currentSrc === current && !resume && !video.error &&
      video.readyState >= 1 && Number.isFinite(video.duration) && video.duration > 0 &&
      !adaptive && playback?.format !== 'dash' && !playback?.live &&
      playback?.seekable !== false && !encrypted && !video.mediaKeys &&
      Number.isFinite(video.playbackRate) && video.playbackRate > 0;
  }
  function speedLocked() {
    return busy || !interactive || !onStage || !!pending || !!accepted ||
      !!restoreTrack || recovering || video.seeking || video.controls || document.hidden;
  }
  function showRate() {
    // A native full-screen control may choose a speed outside the presets.
    // Keep at most one such value, and never offer it as a new choice.
    rate = video.playbackRate;
    if (speed.options.length > rates.length) speed.remove(rates.length);
    const index = rates.indexOf(rate);
    if (index >= 0) {
      speed.options[index].disabled = false;
    } else {
      const actual = new Option(speedLabel(rate), rate);
      actual.disabled = true;
      speed.add(actual);
    }
    speed.value = String(rate);
  }
  function applyRate(requested) {
    try {
      if (video.playbackRate !== requested) video.playbackRate = requested;
    } catch (_) {
      // Some WebViews expose the property but reject individual speeds.
    }
    showRate();
    speedNotice.hidden = rate === requested;
    const index = rates.indexOf(requested);
    if (index >= 0) speed.options[index].disabled = rate !== requested;
  }
  function syncSpeed(afterSeek = false) {
    if (!supportsSpeed()) {
      speedReady = false;
      speed.hidden = speed.disabled = speedNotice.hidden = true;
      return;
    }
    speed.hidden = false;
    speed.disabled = speedLocked();
    if (!speedReady || (afterSeek && !video.controls && video.playbackRate !== rate)) {
      speedReady = true;
      applyRate(rate);
    } else if (!video.seeking && rate !== video.playbackRate) {
      showRate();
      speedNotice.hidden = true;
    }
  }
  video.addEventListener('encrypted', () => {
    if (video.currentSrc !== current) return;
    if (files[index]) files[index].position = 0;
    encrypted = true;
    syncRepeat();
    updateSkip();
    syncSpeed();
  });
  for (const event of ['durationchange','canplay','ratechange','seeking','error',
      'emptied','webkitendfullscreen']) {
    video.addEventListener(event, () => syncSpeed());
  }
  document.addEventListener('fullscreenchange', () => syncSpeed());
  document.addEventListener('visibilitychange', () => syncSpeed());
  speed.onchange = () => {
    const requested = Number(speed.value);
    if (!supportsSpeed() || speed.disabled || speedLocked() || !rates.includes(requested)) {
      speed.value = String(rate);
      return;
    }
    applyRate(requested);
  };
  byId('back').onclick = () => seek(-10);
  byId('forward').onclick = () => seek(10);
  byId('retry').onclick = () => {
    if (!current || !interactive || !onStage || busy || pending || restoreTrack) return;
    const previous = snapshot();
    if (playback) openStream(playback, playback.seekable ? previous.position : 0,
      previous.play, previous.preference);
    else load(current, previous.position, previous.play);
  };
  byId('prev').onclick = () => { if (queueActive()) select(files[index - 1]); };
  byId('next').onclick = () => { if (queueActive()) select(files[index + 1]); };

  // The select holds an opaque pick ID, never a filename or filtered offset.
  function candidate() {
    if (!editing || editing !== files[index]) return null;
    return files.find(item => item.id === queue.value && item !== editing);
  }
  function resumeLabel(item) {
    return queue.dataset.resume.replace('@time@', '\u2066' + clock(item.position) + '\u2069');
  }
  function selectionChanged() {
    const item = candidate();
    byId('queuePlay').disabled = !item;
    byId('queuePlay').textContent = item?.position ? resumeLabel(item) : toggle.dataset.play;
    byId('queueRestart').hidden = !item?.position;
    byId('queueMove').disabled = !item || item === files[index + 1];
  }
  function listQueue() {
    const term = search.value.trim().toLowerCase();
    const options = document.createDocumentFragment();
    let matched = false;
    files.forEach((item, i) => {
      if (term && !item.title.toLowerCase().includes(term)) return;
      const position = (i + 1).toLocaleString(document.documentElement.lang);
      const resumeAt = item !== editing && item.position ? resumeLabel(item) + ' · ' : '';
      const option = new Option(position + ' · ' + resumeAt + item.title, item.id);
      option.selected = item.id === highlighted;
      matched = true;
      options.appendChild(option);
    });
    queue.options.length = 0;
    if (!matched) options.appendChild(new Option(queue.dataset.empty, ''));
    queue.appendChild(options);
    queue.disabled = !matched;
    selectionChanged();
  }
  function closeQueue() {
    editing = null;
    queuePanel.hidden = true;
    byId('transportPanel').hidden = false;
    queueToggle.setAttribute('aria-expanded', 'false');
    queue.options.length = 0;
    selectionChanged();
    search.value = '';
    if (queueActive()) queueToggle.focus();
  }
  queueToggle.onclick = () => {
    if (!queueActive() || files.length < 2) return;
    picking = null;
    editing = files[index];
    highlighted = (files[index + 1] || editing).id;
    search.hidden = files.length < 6;
    listQueue();
    byId('transportPanel').hidden = true;
    queuePanel.hidden = false;
    queueToggle.setAttribute('aria-expanded', 'true');
    queue.focus();
  };
  search.oninput = listQueue;
  queue.onchange = () => {
    highlighted = queue.value;
    selectionChanged();
  };
  byId('queueDone').onclick = closeQueue;
  byId('queueMove').onclick = () => {
    const item = candidate();
    if (!queueActive() || !item || item === files[index + 1]) return;
    files.splice(files.indexOf(item), 1);
    index = files.indexOf(editing);
    files.splice(index + 1, 0, item);
    describeQueue();
    highlighted = item.id;
    listQueue();
    queue.focus();
  };
  byId('queuePlay').onclick = byId('queueRestart').onclick = event => {
    const item = candidate();
    if (!queueActive() || !item) return;
    if (event.currentTarget === byId('queueRestart')) {
      if (!item.position) return;
      item.position = 0;
    }
    closeQueue();
    select(item, true);
  };
  byId('browse').onclick = byId('open').onclick = () => {
    if (!queueActive() || editing) return;
    picking = {generation, play:true};
    input.click();
  };
  input.oncancel = () => { picking = null; };
  input.onchange = () => {
    const request = picking;
    picking = null;
    if (!request || generation !== request.generation || !input.files.length ||
        editing || remote || !onStage || document.hidden) {
      input.value = '';
      return;
    }
    if (input.files.length > 256) {
      input.value = '';
      alertUser(true);
      return;
    }
    const names = new Map();
    files = Array.from(input.files, file => {
      const occurrence = (names.get(file.name) || 0) + 1;
      names.set(file.name, occurrence);
      const title = occurrence === 1 ? file.name : file.name + ' (' +
        occurrence.toLocaleString(document.documentElement.lang) + ')';
      return {id:String(++fileId), file, title, position:0};
    });
    index = -1;
    rate = 1;
    input.value = '';
    byId('choose').hidden = true;
    byId('stage').hidden = byId('tools').hidden = false;
    select(files[0], request.play && queueActive());
    if (queueActive()) (files.length > 1 ? queueToggle : toggle).focus();
  };
  window.addEventListener('keydown', event => {
    if (!current || !interactive || !onStage || event.altKey || event.ctrlKey ||
        event.metaKey || video.controls || event.defaultPrevented) return;
    if (editing) {
      if (event.key === 'Escape' && !event.repeat && !event.isComposing) {
        event.preventDefault();
        closeQueue();
      }
      return;
    }
    if (event.key === 'Escape' && !event.repeat && !event.target.closest('select')) {
      event.preventDefault();
      notify('action', 'back');
      return;
    }
    if (event.target.closest('select,input') || event.isComposing) return;
    if (event.key === 'ArrowLeft' || event.key === 'j') { seek(-10); showHud(); }
    else if (event.key === 'ArrowRight' || event.key === 'l') { seek(10); showHud(); }
    else if (event.key === 'k' || (!event.target.closest('button') &&
        (event.key === ' ' || event.key === 'Enter'))) {
      if (!event.repeat) { togglePlay(); showHud(); }
    }
    else return;
    event.preventDefault();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) forgetQueuePositions();
    if (!sleepDue() && document.hidden) command({action:'pause'});
  });
  window.addEventListener('pagehide', () => {
    // Sample the acknowledged stream before invalidating its generation.
    // progress() also cancels the seek timer and skips duplicate positions.
    progress();
    cancelSeekFlush();
    cancelGesture();
    video.textTracks?.removeEventListener?.('addtrack', embeddedChanged);
    video.textTracks?.removeEventListener?.('removetrack', embeddedChanged);
    if (track) track.oncuechange = null;
    releaseEmbedded();
    ++generation;
    ++captionItem;
    forgetQueuePositions();
    current = '';
    clearTimeout(deadline);
    clearTimeout(trackTimer);
    clearTimeout(hudTimer);
    clearTimeout(toastTimer);
    clearTimeout(meterTimer);
    clearTimeout(unlockTimer);
    accepted = pending = restoreTrack = fallbackRestore = null;
    if (adaptive) adaptive.close();
    video.pause();
    video.removeAttribute('src');
    video.load();
    if (objectURL) URL.revokeObjectURL(objectURL);
    picking = editing = null;
    files = [];
    clearTrack();
  });

  const flutterUi = document.body.classList.contains('flutter-ui');
  let lastHudAt = 0, lastHudJson = '', waitingState = false;
  function emitHud(force = false) {
    if (!flutterUi) return;
    const now = performance.now();
    if (!force && now - lastHudAt < 220) return;
    const range = bounds();
    const posSec = decoderPosition();
    const durSec = range ? Math.max(0, range[1] - range[0]) :
      (Number.isFinite(video.duration) && video.duration > 0 ? video.duration : 0);
    let bufSec = posSec;
    if (video.buffered && video.buffered.length) {
      for (let i = 0; i < video.buffered.length; i++) {
        if (video.buffered.start(i) <= posSec + 0.5 && video.buffered.end(i) >= posSec) {
          bufSec = video.buffered.end(i);
          break;
        }
      }
    }
    const vSel = byId('variant'), aSel = byId('language');
    // A failed or uncommitted decoder can still expose the previous
    // manifest's selectors. Do not present them as actionable tracks.
    const tracksReady = current && video.currentSrc === current && !video.error &&
      byId('notice').hidden && !pending && !accepted && !restoreTrack && !recovering;
    const qs = tracksReady && !vSel.hidden ? Array.from(vSel.options, o => [o.value, o.textContent || '']) : [];
    const as = tracksReady && !aSel.hidden ? Array.from(aSel.options, o => [o.value, o.textContent || '']) : [];
    const sec = currentSection();
    const loading = waitingState || !!pending || !!restoreTrack || recovering ||
      (!!current && !video.error && byId('notice').hidden && video.readyState < 3 &&
        (intendedPlay || !video.paused || !!resume));
    const payload = JSON.stringify({
      p: Math.max(0, Math.round(posSec * 1000)),
      d: Math.max(0, Math.round(durSec * 1000)),
      b: Math.max(0, Math.round(bufSec * 1000)),
      pl: !video.paused && !video.ended,
      bf: loading,
      en: !!video.ended,
      lk: !!range && range[1] > range[0],
      lv: !!playback?.live,
      v: Math.round((video.muted ? 0 : video.volume) * 100),
      m: video.muted || video.volume === 0,
      r: rate,
      sr: !!supportsSpeed(),
      q: tracksReady && !rendition.hidden ? playingTracks.textContent || '' : '',
      qs,
      cq: qs.length ? vSel.value || '' : '',
      as,
      ca: as.length ? aSel.value || '' : '',
      sk: sec ? sec[0] : '',
      ske: sec ? sec[2] : 0,
      er: !byId('notice').hidden,
      lf: files.length,
      li: Math.max(0, index),
      ln: files[index]?.title || '',
      hm: !!current,
      // Only the selected local file can request video orientation. Ignore
      // the previous decoder's dimensions and cover art on audio files.
      hv: !!objectURL && current === objectURL && video.currentSrc === current &&
        !files[index]?.file.type.startsWith('audio/') &&
        video.videoWidth > 0 && video.videoHeight > 0,
    });
    if (!force && payload === lastHudJson) return;
    lastHudAt = now;
    lastHudJson = payload;
    notify('text', 'hud:' + payload);
  }
  if (flutterUi) {
    video.addEventListener('loadstart', () => { waitingState = true; emitHud(true); });
    video.addEventListener('waiting', () => { waitingState = true; emitHud(true); });
    video.addEventListener('stalled', () => { waitingState = true; emitHud(true); });
    video.addEventListener('seeking', () => { waitingState = true; emitHud(true); });
    video.addEventListener('playing', () => { waitingState = false; emitHud(true); });
    video.addEventListener('canplay', () => { waitingState = false; emitHud(true); });
    video.addEventListener('canplaythrough', () => { waitingState = false; emitHud(true); });
    video.addEventListener('loadeddata', () => { if (video.readyState >= 3) waitingState = false; emitHud(true); });
    video.addEventListener('seeked', () => { if (video.readyState >= 3) waitingState = false; emitHud(true); });
    video.addEventListener('error', () => { waitingState = false; emitHud(true); });
    video.addEventListener('ended', () => { waitingState = false; emitHud(true); });
    video.addEventListener('pause', () => { if (!pending && !restoreTrack && !recovering && !resume) waitingState = false; emitHud(true); });
    video.addEventListener('timeupdate', () => emitHud(false));
    for (const ev of ['play','durationchange','volumechange','ratechange','resize','loadedmetadata','progress','emptied']) {
      video.addEventListener(ev, () => emitHud(true));
    }
  }

  if (remote) {
    if (address.test(remote)) {
      video.crossOrigin = 'anonymous';
      const data = document.body.dataset;
      const initial = Number(data.resume);
      openStream({ticket:remote, format:data.format, sequence:0, live:data.live === 'true',
        seekable:data.seekable === 'true'},
        Number.isInteger(initial) && initial > 0 && initial <= 0xffffffff ? initial / 1000 : 0,
        true);
    } else {
      alertUser(false);
    }
  }
  emitHud(true);
  notify('ready');
})();
''';
