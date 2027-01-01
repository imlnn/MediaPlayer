# Local queue in the Sonora player

Implement the [Playing Next flow](../specs/2027-01-01-sonora-queue.md) in the SwiftUI client for iOS and macOS 26+.

- [x] Reproduce the missing action in MediaPlayerUITests with a paused Soundcheck song and two extra copies. Check distinct positions, direct playback, removal and the empty tail.
- [x] In SonoraTests exercise duplicate entries, stable AVPlayer identity, system controls, stale edits, session changes and preparation failure.
- [x] In SonoraPlayer bind upcoming actions to the displayed queue version and reuse PlaybackQueue and prepareCurrent.
- [x] Connect SonoraTransport to a queue sheet using shared artwork and Sonora colors. Inspect iPhone screenshots and update Docs/Sonora.md.
- [x] Run Sonora, playback queue and controls tests on Mac and iOS, the iPhone flows, package tests and bundle checks. Keep signing and Xcode preferences out of the fork.

## Verification

Run the SonoraTests, SonoraIntegrationTests, PlayerControlsTests and PlaybackQueueTests suites on Mac and in an iOS simulator. Run the five Sonora flows in MediaPlayerUITests. For testSonoraPlayingNextHandlesDuplicateTracks inspect local-queue and local-queue-end in both appearances. A short demo song should stay paused during edits. Confirm that the Lock Screen can no longer advance after the last upcoming occurrence is removed in the system playback fixture.

Run the SonoraKit package tests and the Sonora configuration tests. Use Tests/verify_sonora_bundle.py on the macOS, simulator and device builds.
