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

## Session expiry during a transfer

If the local Clavis session expires after a successful session check, the next SDK request must stop before making a network call. The app cancels pending work, discards partial files and keeps completed downloads and artwork available offline after restart. A new sign-in still replaces the offline library. HTTP 401 and 403 still revoke access. An operation belonging to a replaced session must never send a range using the new account or clear its library.

Exercise expiration between two ranges, on refresh, when preparing a stream and when fetching artwork. Verify that a single-range original decodes independently of the test for an ETag change between two blocks. Compare audio from the streaming asset and the file after seeking without requiring an active audio route.

## Accurate FLAC positioning

A seek on a variable bitrate recording must start at the requested content on both paths. Test using a generated tone whose frequency changes each second. Compare the decoded samples against the source after a forward and a backward seek on the same asset. Enabling accurate timing must keep range reads bounded and avoid reading the entire long track just to prepare playback. Keep offline requests local. Avoid polling or altering the audio route on a sleeping host.

## Listening with the screen locked

The same SonoraPlayer must own the transport in Trackfold, Control Center and the iPhone Lock Screen. After successful activation, show the current title, performer, album, artwork where available, queue position, elapsed time, playback rate and duration. Use only display metadata. Never pass a source URL, session, storage path or S3 key to system controls. Keep the cached picture available offline. An updated catalog must refresh the visible information without replacing the current AVPlayer item.

Connect play, pause, toggle, previous, next and position changes to the existing player and queue. Repeated play and pause commands must be idempotent. Reject nonfinite positions, preserve the normal seek bounds and honor the queue repeat setting. Commands from an old item or session must not affect a later item. Browsing, denied audio activation and downloads alone must not claim controls. Clear metadata and unregister only Sonora’s handlers on switching to Music, stopping, losing access or signing out. A late picture or queued command cannot reacquire controls.

Exercise a fake system sink and an isolated player on the shared model. Inspect both compiled platforms for the media adapter. Keep physical headset, lock screen and route checks as device tests.

## Replacing the offline account

The Clavis browser may be cancelled. Previous downloads must remain usable until the server accepts the new sign-in. After that acceptance, the app must invalidate the old library on disk before the SDK stores the new session. The old queue, artwork and in-flight work must no longer appear. Restarting between Keychain persistence and cleanup must never expose the old files even when both catalogs have identical track IDs and sizes.

The SDK must allow the app to prepare the change after validating the response, check cancellation and sign-out again and then persist. The app owns the offline store. A failed local credential write rolls the change back if the initiating account still owns it. If the operation is interrupted with an uncertain result, the next launch must withhold the previous downloads and retry cleanup. A failed invalidation must prevent persistence. A successful account switch must clear orphaned files even if the current in-memory list is empty. The marker contains no user data or credentials and belongs to one download root.

Cover the commit boundary, browser cancellation, denied sign-in, a failed local write, inaccessible storage, a simultaneous sign-out and a different offline root with executable tests.
