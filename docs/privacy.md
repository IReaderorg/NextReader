# Local privacy controls

Use **More → Settings → Security & Privacy** on Android or Windows. All protections start off. Enable **App Lock** to set a four-to-six digit PIN or a password. Keep a copy of your own books and check that you remember the secret. The app has no password reset service. Replacing or removing the current secret requires it again.

After setup you can enable Android biometrics or Windows Hello. Enrollment requires the current app secret and a successful system prompt. A PIN or password remains available if the hardware changes, the system dialog is dismissed or access is denied. See [Flutter local authentication](https://pub.dev/packages/local_auth) for the platform distinction.

The lock protects access through the interface. It does not encrypt the library database or exported files. It does not hide system media controls, stop narration or prevent a process with filesystem access from reading books. Removing all application data can also remove the lock. The web preview never opens the device credential store.

## Lifecycle

- On a fresh launch the app checks local privacy settings before it constructs the library. Returning from the background restores the current screen after authentication. The default timeout is immediate. **Never** leaves the current session unlocked when returning from the background. A fresh launch still checks credentials.
- The verifier uses a new random salt and [Argon2id](https://docs.rs/argon2/0.5.3/argon2/) on an asynchronous Rust worker. Only the verifier and settings are stored by the platform credential adapter. After five failed attempts the session starts imposing a temporary delay. The delay is in memory and ends when the process dies.
- Android excludes the device-bound vault from backup and device transfer. The portable book backup contains neither the verifier nor any credentials. Re-enable your lock independently on another device.
- **Secure Screen** requests [Android window security](https://developer.android.com/security/fraud-prevention/activities) or [Windows display affinity](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-setwindowdisplayaffinity). These OS facilities cannot guarantee protection from all capture methods. **Hide Content** blurs book images until tapped and hides them again after backgrounding. Titles and authored fallback artwork remain visible.
- **Show NSFW Content** controls visibility and network access for publisher-marked sources. It does not classify unmarked material, remove downloaded text or conceal existing records.
- **Adult Content Lock** appears after setting a PIN or password. To use a marked source, turn on **Show NSFW Content**, then select **Unlock · 18+** in Discover, Sources or a filtered repository. Confirm with your app PIN or password. The app lock and device unlock never grant this separate access. Select **Adult Content Lock** again to close it. Leaving the app, changing the secret or starting a fresh session also closes access, even during the app lock grace period. Open review, book and live chapter screens hide their contents. This uses publisher ratings, so an unmarked source or a previously saved offline book remains accessible.

## Checks

The security tests use simulated secrets and in-memory repositories. The Android probe and Windows integration test run the native verifier, query device authentication availability without enrolling or prompting, and toggle the display flags on a test window. An enrolled owner still needs to exercise the real unlock prompts and check capture behavior with their display setup. The Windows build keeps a temporary, target-specific MSVC compatibility setting for the coroutine mode required by local_auth_windows 2.0.2.
