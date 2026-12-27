# Android background work and private verification

## Downloads

Use **Notifications and platform** to opt into Android scheduling on this installation. The manual queue works independently. Previous settings or a restored library cannot grant restart permission. Pause an active manual transfer before changing ownership. After opting in, add or explicitly resume a selection. The reader keeps the queue, the source grants and the chapter data in Rust. Android schedules a bounded slice using [WorkManager constraints](https://developer.android.com/reference/androidx/work/Constraints.Builder).

- The platform passes the private app root, an approval identifier and a run identifier into the packaged engine. There are no chapter titles, credentials or URLs in the request or notification. The scheduled job checks database identity and the exact supported schema before processing work.
- The Rust worker accepts only the current queue owner, revision, URL, source digest, grants and content rating. A paused or failed selection, an interrupted manual session or a previous CLI job needs its own explicit recovery. A challenge returns to the reader for review. A new approval never reactivates an older job.
- Android checks power and network requirements. A delayed request carrying older constraints cannot run after a settings change. Wi-Fi mode also checks the active network, rejects mobile and VPN transports and restricts connections to the selected interface. Network changes cancel the slice. Platform DNS resolution and an already accepted request can finish after cancellation.
- A slice stops at 64 attempts or 120 seconds. Persisted checkpoints let the next worker continue. Android can delay the next run. Force-stop can require reopening Omnira. Turning scheduling off pauses work covered by that enrollment. A pause action from an old notification cannot affect a new run.
- Notification permission is separate. Refusing it leaves scheduling usable. Alerts can report progress and completion. Opening one goes through the normal protected reader. Foreground browser, desktop, CLI and reader-initiated requests do not inherit Android policy.

No periodic source updates, quiet hours or automatic restart of previously interrupted manual selections are implied.

## Backup and speech boundaries

Review the [local backup destination and retention](../backup.md#scheduling-local-backups-on-android) before enrolling. Scheduled backup is a separate consent and worker. App lock, restore, an app upgrade or a different library invalidates the approval. Unencrypted exports can be visible in shared storage. The publication limit stops the schedule. It does not remove older files.

A manual document-provider handoff checks the grant before creating a private archive. Android validates the file, descriptor, owner and link count before it detaches the cache entry. Flutter does not delete the path after handoff. The provider must return an identifiable new empty file in the granted tree. A missing or contradictory identity prevents writing. After interruption check for a partial document before retrying. An interrupted handoff can leave a private stage before the native writer accepts it. Never infer ownership from a name alone.

An older listening position is a local recovery option. The selected chapter, stored text identity and cursor must agree. Ambiguous identical headings require an explicit choice and a fresh check. Recovery moves the idle cursor. Playback starts only when the reader chooses Play. A manual pause or loss of the active session invalidates automatic focus recovery.

## Test only the disposable packages

Use an authorized Android target with the primary profile active. Reserve one device run at a time. Use the host checkout that built and signed the test APK. The probe verifies the exact installed bytes and an existing ownership receipt before any replacement or profile access. Keep the private receipts in the ignored workspace. Never substitute a personal profile or copy an ownership receipt to a different device.

Run this command by itself to check media controls without speech.

```powershell
./tool/dev.ps1 native -Device $device -SpeechControlsProbe
```

The signed speech probe opens its private Media3 controller and skips engine
selection and synthesis. With other media idle, the probe simulates temporary
focus loss, seeks while suspended, checks a single resume, then verifies that
Pause, permanent loss and Stop each cancel automatic resume. It never requests
system audio focus. A pass covers controller state and the playback policy.
Actual focus delivery, disconnects, background and lock-screen playback,
hardware controls and service shutdown still require separate device checks.

Use `./tool/dev.ps1 native -Device $device -DocumentProbe` on API 29 or
later to exercise backup delivery with a private in-process provider.
No shared folder or persistent grant is needed. A completed write whose
identity or size cannot be confirmed after close is left in place.
Check the destination before trying again.

Choose other checks separately. The speech probe can request file synthesis.

```powershell
./tool/dev.ps1 native -Device $device
./tool/dev.ps1 native -Device $device -SpeechProbe
./tool/dev.ps1 native -Device $device -DownloadProbe
```

The general integration suite, silent speech instrumentation, download restart exercise and [startup profile](android-startup.md) use distinct packages. The specialized debug targets have no reader launcher. Never run a raw Flutter integration command against the phone.

The speech probe opens its own Media3 session. It sends play, pause, paragraph navigation and stop through that session. An engine-reported local voice must be installed, explicitly selected and rechecked for file-only synthesis. Only fixed synthetic words are permitted. The probe checks the callbacks and a bounded WAV then deletes its own temporary file. It cannot prove audible output, silence from other apps, the selected engine’s actual network behavior, hardware controls or lock-screen operation.

Use validated Wi-Fi without VPN for the download exercise. Build the project's existing test WASM module first. The host stages the exact compiled fixture under the signed package’s private cache. Bounded, one-use receipts bind each reply to the launch and expected phase without forwarding a network port. The app supplies synthetic challenge pages through the verified WebView handoff for 96 active chapters, a paused chapter and a cancelled chapter. This exercises the real WASM guest and scheduler using local pages. Verify HTTP and live provider behavior separately. The first launch must commit at least 24 chapters with more than 64 still pending. This checks both persisted progress and WorkManager continuation while preserving normal chapter pacing and both 95-second deadlines. After a confirmed partial checkpoint it stops only that authenticated test process. A successful second launch must complete the original selection, check the text offline and handle explicit resume while leaving the cancelled chapter unavailable. Only the exact synthetic records can be removed.

The signed probe also reads the installed guest's Select choices. It checks the filtered and unfiltered versions of the same single-page listing, including the end-of-list signal. The fixture accepts the choice without narrowing its result. A previously completed, authenticated probe can advance an older database through the normal engine open. It must pass integrity and empty-library checks before creating any new work. The Samsung debug exercise verified the upgrade from schema 23 to 24 and a subsequent clean run at schema 24.

If the host lost its connection **after recording the stop checkpoint**, resume from the same checkout.

```powershell
python -B tool/android_download_probe.py --device $device --resume
```

If the host lost its reply or Android delayed the job, the usual fresh run refuses the active library. Use the same checkout and compiled fixture. The explicit recovery below verifies the old installed APK, original owner marker, matching signer and a newly built probe. It preserves the installation and rechecks the exact synthetic source, URLs, queue and every available chapter. An incomplete selection requires revoked scheduling, a paused or failed job and exact progress. The cancelled chapter must remain unavailable and the last job must be paused, failed or complete with matching text. It starts no transfers. Only after those checks does it remove the three synthetic books and the test source. A failed check leaves the profile for review.

The regular scheduler probe checks for [Android idle restrictions](https://developer.android.com/training/monitoring-device-state/doze-standby) before proceeding. When the OS defers work, let the phone return to ordinary foreground use. Leave device sleep, networking and battery policy unchanged. The separate recovery command can verify an interrupted test without enrolling again.

```powershell
./tool/dev.ps1 native -Device $device -DownloadProbe -FinishInterruptedDownload
```

An incomplete run is not evidence of restart. Preserve unrecognized or inconsistent state. A resumed checkpoint is recovery evidence. Use a fresh two-launch run to verify the complete sequence. Record test scope, build type, fixture and aggregate outcomes in the [progress log](progress.md). Keep identifiers, host receipts, provider data and device logs private.
