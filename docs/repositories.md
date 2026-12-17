# Source repositories

Open **Repositories** from the sources manager. Use **Add repository** to pick a preset or enter a name and a public HTTPS index URL. Saving, editing, reordering, disabling and restoring a repository work offline. They do not contact its publisher. Use only public addresses. URLs are stored in the application preferences, so omit access tokens and private links.

Tap a repository for its full URL and management actions. **Open repository** uses the existing source review form with the saved address. **Refresh** fetches the selected index and checks installed sources. **Review all sources** opens that result without fetching it again. Selecting an update opens only that entry. Installation and script permissions stay with the review screen.

A disabled repository cannot be opened or refreshed through the manager. Editing its URL clears the old check. Removing it stops future checks from this list. Installed sources, their permissions and saved books stay in place. Disable or remove the individual source to stop its use.

## What gets saved

The preference `sourceRepositories.v1` holds one ordered list of up to 64 names, normalized URLs, enabled flags and last successful check counts and timestamps. The manager replaces the list after storage confirms the write. Malformed records fail closed. The manager keeps one checked index in memory and clears its review choices on a new request. It never persists a publisher’s JSON, script or grant. A failed refresh keeps the last successful check metadata visible.

The shared `previewSource` path applies the source index size, parsing and redirect rules from [the source format](source-format.md). It is used only on request. The pin identifies the URL. It cannot verify the publisher or guarantee an immutable index. A changed index at that URL requires review again. Removing, disabling or replacing the pin invalidates a pending response, including a later re-add of the same URL. Reordering keeps the same pin.

## Update eligibility

* The installed source must come from the exact index URL. Local imports and sources from another URL are excluded.
* A declarative source or reviewed port must retain its ID, package, format and site origin with a higher integer version. Unknown APK and JAR editions stay in manual inventory.
* Script updates must keep the exact module ID, package, format, script origin and initializer. IReader Kotlin/JS compares integer codes. LNReader compares numeric dotted versions with an optional leading `v` and treats trailing zeros as equal. Ambiguous version labels remain available in manual review.
* Source updates require confirmation. No background polling, automatic package download or unattended update runs in the manager.

The original IReader workflow is in `presentation/src/commonMain/kotlin/ireader/presentation/ui/home/sources/extension/RepositoryManagementScreen.kt`. The NextReader manager keeps the explicit add, synchronize, disable and remove operations, plus editing and reordering. Use `flutter test --no-pub test/sources/repositories` from `app` for the synthetic offline scenarios.
