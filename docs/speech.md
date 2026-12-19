# Listening to a chapter

Open a chapter and select **Listen**. The listening screen opens without speaking. Tap a paragraph to choose a starting point, then select **Play**. Tapping during playback moves to that paragraph and preserves the current play or pause state. The chapter, paragraph and play controls keep their positions when you reach the first or last chapter.

Open **Content** to choose another local chapter, reverse the list or locate the current chapter. Open **TTS Settings** for voice, speed, pitch, page mode, reader typography, paper, alignment and playback options. **Auto-next Chapter** queues one local chapter ahead. If the next chapter is unavailable, playback finishes the current one. Selecting **Fullscreen** hides the controls. Tap the text again to restore them. **Immersive mode** opens future listening sessions in fullscreen.

The counter shows the current paragraph and the number of nonempty paragraphs. The player starts at 18 sp with left alignment. It remembers its own font size, alignment and optional listening palette. Typeface, weight, line height and paragraph spacing follow reader settings. Under **Use Custom Colors**, select a paper color, active and inactive text colors, or a transparent highlight. The listening palette never overwrites the reader’s paper.

Choose **Sleep Timer** to select a preset, enter 1–120 minutes, or switch it off. The countdown starts with playback. The operating system owns the timer, so closing a drawer or advancing to a queued chapter keeps the original deadline. Reopening the player displays the remaining time. When it expires, narration pauses.

## Following the text

The reader highlights the current paragraph by default. **Sentence Highlighting** uses punctuation near the latest native speech position, including Persian and CJK sentence endings. Accuracy depends on the voice. Android engines can report positions within an utterance. The Windows player reports the start of each short passage. Turning off the current paragraph highlight removes the highlight without changing saved notes. Playback still follows the current text in the listening screen.

Adjacent chapter buttons are enabled only for chapters available on this device. A manual jump requests the target on demand, checks the expected playback identity again on the native thread, and keeps pause state and the sleep deadline. A delayed request cannot restart stopped playback. Automatic playback, initially off, still queues only one chapter. The signed offset passed to the reader loader is relative to the displayed chapter when the controls opened.

Going Home, changing apps and closing a drawer leave playback running. Back from the listening screen pauses the matching session by default. Disable **Pause when leaving the player** to listen outside the reader. Playback and display preferences are stored locally in a single versioned record.

## Translation and replacement

Opening the player uses exactly the words displayed in the reader, including an existing translation. **Translate Chapter** opens the same confirmation and service controls as the reader. The player never translates unattended chapters. When a local translation is available, **Read Translated Text** switches between the translation and the locally prepared source text. Translated playback stays in that chapter. Switch back to the source to resume chapter navigation or automatic playback.

**Manage Text Replacements** opens the shared book and global rules. After a change the player prepares the original chapter again, discards any stale translation and checks that the same chapter is still active before replacing playback. Switching versions preserves pause state and sleep deadline. Translations are held in the current session only.

## Voices and privacy

On Android, open **TTS Settings** and **Select Voice** before playing to browse the device’s speech engines. Search by name or language, filter by locale, or limit the list to voices marked offline. Browsing a different engine uses a short-lived silent client and leaves the current selection unchanged. When an engine advertises an installer, **Download** opens its voice-data installer. Refresh the list after returning.

Android reports network requirements and installation status through [Voice](https://developer.android.com/reference/android/speech/tts/Voice). NextReader prefers an installed offline voice in the default locale. Selecting a network voice requires confirmation for that specific engine and voice. The choice applies to subsequent chapters until the voice or engine changes. The app cannot verify what a third-party engine does internally. Only use an engine you trust. Install a local voice if the default engine cannot offer one.

Windows uses the same searchable picker with [installed Windows voices and language tags](https://learn.microsoft.com/en-us/uwp/api/windows.media.speechsynthesis.voiceinformation). The app must remain open. Web and WebView2 use the browser’s available speech voices. Some voices require network access. The browser tab must stay open and the browser may suspend playback or delay timers in the background. NextReader includes no bundled neural models or remote speech service credentials.

## Optional speech servers

The initial selection uses device or browser voices. Open **TTS Settings** while stopped and choose **Settings** beside **Current Engine** to set a temporary voice server. This choice lasts while the player or session is open. **Use Remote TTS** turns it off for this player.

Open **Audio Studio** to save an engine profile in the current library. Tap a profile to make it the default for future sessions. Selecting **System Default** restores device or browser voices and keeps your profiles. Removing a selected profile also restores the system default. A competing edit in a different window must be reviewed before a new save.

Only choose a service you run or trust. NextReader accepts an HTTPS origin with an optional port or an HTTP loopback address where device policy permits it. On native Android, `localhost` refers to the phone. In a browser it refers to the machine running the NextReader server. Credentials, access keys, queries and redirects are unsupported.

Saving a choice sends nothing to the voice provider. **Test synthesis** shows the destination and requests permission to send the sample. It reports the audio format and duration. Testing a sample does not grant access to any book.

**Play** shows the full destination and asks for confirmation. The approved session can send text from this book, including selected translations, replacements, chapter jumps and automatic playback. Each provider request carries only the active passage, up to 320 UTF-16 code units, plus the configured synthesis inputs. A queued chapter stays local until its audio is needed. Selecting **Stop** revokes the session. Pausing or seeking cancels requests in progress. Data already received by a server is outside the app’s control.

### Piper and Kokoro

Piper HTTP receives a JSON `text` field at `/` and an optional `voice` name. For Kokoro and other OpenAI-compatible servers, enter a model, voice and speed from 0.25 to 4.0. NextReader requests WAV audio from `/v1/audio/speech`.

### Coqui

NextReader submits a form to [Coqui’s `/api/tts` endpoint](https://coqui-tts.readthedocs.io/en/latest/server.html). The app supplies the `text` field. Use the optional `speaker_id` and `language_id` fields only if your model requires them. You can use your own offline model through a local server.

### Gradio

Enter the API name and an ordered JSON array of inputs. Include `"{text}"` exactly once. For example, `["{text}", "en", 1.0]` suits an endpoint that accepts text, language and speed in that order. Use only strings, numbers, booleans and nulls. Pick the zero-based audio output index. NextReader submits to [Gradio’s call API](https://github.com/gradio-app/gradio/blob/main/gradio/routes.py) at `/gradio_api/call/{name}`. Enable **Legacy Gradio endpoint** only for servers using [`/call/{name}`](https://github.com/gradio-app/gradio/blob/main/guides/09_gradio-clients-and-lite/03_querying-gradio-apps-with-curl.md). The server must return an event ID, a complete event with an array of outputs and a same-origin Gradio audio file. NextReader never probes other endpoints when a request fails.

### Limits and playback

The app accepts uncompressed 16-bit PCM WAV, mono or stereo at 8–96 kHz, up to 6 MiB and 90 seconds per passage. A synthesis request times out after 45 seconds, including all Gradio stages. Samples and playback requests share the 320-unit limit. Audio stays in memory. Pausing, seeking and resuming can repeat a short passage, and slow servers can introduce gaps. Speed works on Android, Windows and the web. Android also supports pitch for server audio. Windows and browser pitch controls apply to system voices. If the Flutter session or server becomes unavailable, playback stops. NextReader does not forward the text to another provider.

Before playback, Rust checks the WAV structure against the actual payload length. The audio data must be the final chunk. The parser accepts at most 64 chunks and a data header beginning within the first 64 KiB.

Web and WebView2 send each request through the configured NextReader server. For long paragraphs the server computes safe passage boundaries once. Web Audio plays the validated WAV in the current tab. The browser checks that audio output is available before it sends text for synthesis. If playback fails, open the player and choose **Play** to authorize a new session.

## State and ownership

- `SpeechRepository` is the playback port. `VoiceRepository` handles voice discovery and selection. The native Android service and Windows runner own audio, media controls, timers and the pending chapter. `WebSpeechController` coordinates browser voices and `WebAudioOutput`. `ServerSession` limits platform requests to the approved book, validates requested ranges and discards late responses.
- Rust owns endpoint validation, profile persistence, provider protocols, cancellation and WAV validation. The native and HTTP adapters use the same operations. A fresh opaque ID identifies each individual probe or playback request. A probe returns metadata only. Playback returns one verified WAV at a time.
- The device remembers one listening position for each of up to 64 recently updated books. Resume requires an exact match to the previously narrated chapter text and title. A changed chapter starts from its beginning. The private record contains book and chapter fingerprints and a UTF-16 offset. It does not contain titles or prose. A new incognito session neither reads nor updates positions. **Clear listening position** asks before clearing saved positions for every book and suppresses further saves for the active chapter.
- `SpeechFeed` shares a single native event stream. Passive readers receive the current paragraph only when the title and displayed text match the narration identity. Reopening the player during playback reuses the current state. Opening a book alone does not start a speech engine.
- Foreground Android playback uses Media3, audio focus and headset disconnect handling. An engine change invalidates pending callbacks before the replacement client starts. Playback preserves the queued chapter and timer while changing voices.

Continuous playback mounts nearby text windows only. Each window contains at most 3,840 UTF-16 units, with a preference for paragraph and word boundaries. A sparse progress index counts nonempty paragraphs without copying the full chapter into strings. A long unwrapped paragraph follows a smaller visible range while the previous and next paragraph buttons keep their original behavior. Paged playback applies the spoken text style after clipping to the visible page.

## Verification

From `app`, run `dart test/speech/window_checks.dart`, `dart test/speech/session_checks.dart`, `flutter test --no-pub --concurrency=1 test/architecture_test.dart test/speech test/l10n test/bridge/http_api_test.dart` and `dart analyze lib/features/speech test/speech`. The native library integration suite includes `integration_test/speech_service_cases.dart`, which uses a temporary database and loopback HTTP server to verify reopening, conflicting edits, audio and active cancellation. The browser controller tests cover authorization, passage boundaries, seeking, pause and failure without external requests.

After a Windows debug build, run `./windows/runner/tests/run.ps1` from `app` to check muted WinRT playback, storage, voice discovery and the Flutter channels. From `app/android`, run `./gradlew --offline :app:testDebugUnitTest`. Windows exercises the media player with muted system speech and a synthetic silent waveform. No external account, server or real reading data is required. Actual engine availability, voice-data installation, calls, Bluetooth disconnects and lock-screen audio require separate device checks.
