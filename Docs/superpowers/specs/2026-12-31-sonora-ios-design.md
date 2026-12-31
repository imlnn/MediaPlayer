# Sonora in Trackfold on iOS 26 and macOS 26

## Approaches

A separate iPhone tab would give Sonora a second search and a second collection of artists. Use the existing Trackfold library instead. The app already supports iOS and macOS. Share the catalog, player, persistent downloads and artwork. Adapt the controls and presentation anchor for each platform. Keep the existing Music integration.

## User flows

* On first launch the user can sign in to Sonora through Clavis without granting Music access. Present the sign-in from the window that received the tap. Cancelling leaves the player and any saved music alone. The server and redirect scheme stay fixed. Only the listening API is available.
* Browse songs, albums and artists, search and switch between All, Music, S3 and Downloaded. Show the S3 badge and download status. A search can narrow playback. Download Album still takes the complete release in disc order.
* Start a FLAC and use the bottom player to pause, change tracks, seek and pick an audio route. Audio continues with the screen locked. Starting Music leaves Sonora. Changing filters or signing in does not start audio.
* Local FLACs and thumbnails survive a normal restart or a temporary outage. A retry must discard a partial download. A denied account or explicit sign-out stops the player and clears its local library. A late response cannot publish old data. One account per installation. Clear local downloads before switching accounts.
* Use a separate bundle identifier, keep the same iOS audio background mode and compile the app for iOS and macOS from 26.0. No automatic release, signing key, private configuration, Pi controls or live credentials belong in the branch.

## Verification

Run the shared player tests with fake sources and isolated storage. Exercise offline reload, cancellation, stale tasks, duplicate taps, denied access, different stores and audio activation failures. Verify both app bundles and inspect the compiled deployment versions. An iPhone run with real Clavis, screen lock and AirPlay requires a signed build on a device.
