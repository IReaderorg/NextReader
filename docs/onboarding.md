# First-run setup

NextReader uses the same three stages as IReader’s active Android onboarding screen. The Flutter page has no platform calls, credentials or network client. The host provides a single `OnboardingRepository` for the lifetime of setup and shows the library only after the completion write succeeds.

| Stage | User choice | Persistence |
| --- | --- | --- |
| Welcome | Review the current language, or open the same language picker as Settings. | A supported device language is used until the user saves an explicit choice. English is the fallback. |
| Storage Setup | Select a folder for local backups or use app storage. | The platform owns persistent grants. Library records and reading progress stay in private app storage. |
| Cloud & Community | Review offline operation, or opt into each available service separately. | Both switches default to off. Saving setup never starts an upload. |

Only **Get Started**, the storage actions and **Complete Setup** advance the flow. System Back and the visible Back action return to the previous step. Selecting a language applies it immediately. Every page scrolls on a small screen or at larger text sizes. The progress indicator respects reduced motion.

## Storage and consent contract

- Offer the folder picker only when the platform can persist the result. Return a display name on success or null on cancellation. A failure must leave the previous usable choice intact. The screen does not render platform exception text.
- Choosing app storage keeps any files the user already saved in a different folder. If the user cancels or denies access, they can retry or finish with app storage. The UI never requests unrestricted storage access or notification permission on startup.
- Only advertise a service that is configured and ready for user consent. The flow rechecks capabilities before sending the choices to the repository. The platform owner commits the choices and completion together. Any subsequent network activity needs its own authorized service integration.
- The UI prevents duplicate submissions while a platform call is pending. The host must take the user out of setup after `onComplete`. Failed writes leave the current step available for retry.

## Reference and scope

The active IReader flow is in `MainActivity.kt` and `presentation/ui/onboarding/OnboardingScreen.kt`. It requires a shared storage folder and enables cloud options by default. NextReader offers private storage on every platform and requires explicit consent for optional services. The source-creation tutorial belongs to the separate source editor. It is outside the startup flow.

## Verification

Run `flutter test --no-pub test/onboarding test/l10n` from `app/` for behavior, locale changes, RTL and larger text. Widget tests use an in-memory platform substitute. Verify durable access, cancellation, revoked permissions and relaunch behavior separately on each native host.
