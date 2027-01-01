# Trackfold Sonora player implementation plan

**Goal** Keep the controls reachable on rotation and open the current song's details or Pi proposal without leaving playback.

**Architecture** SonoraTransport owns layout and presentation. Reuse SonoraArtwork, SonoraTrackInfo and PiRemoteView with the active SonoraPlayer. Keep audio handling in SonoraPlayer and authorization in the current controller.

**Stack** SwiftUI, AVKit, Swift Testing, XCTest and the local SonoraKit package on iOS and macOS 26+.

**Spec** [Playing a Sonora track in Trackfold](../specs/2027-01-01-sonora-transport.md)

- [x] In MediaPlayerUITests/MediaPlayerUITests.swift launch the offline demo, pause the local song, rotate and check the visible slider, actions and transport. Capture the failure on the old build and verify the missing menu independently.
- [x] In MediaPlayer/Features/Sonora/SonoraTransport.swift use the available width and height for an adaptive player and preserve large type. Anchor the menu to the song. Check that the selected controller still belongs to the player before presenting PiRemoteView. Keep the existing confirmation.
- [x] Exercise the menu from the paused player. Inspect the details and cancel a proposed Pi replacement. Rotate back and check paused playback. Verify the existing Sonora tests and compiled bundles on both platforms.
- [x] Update Docs/Sonora.md, check the exact published diff and retain only the source and verification results. Keep signing and Xcode scheme preferences local.

## Verification

Run the SonoraTests, SonoraIntegrationTests, PlayerControlsTests and PlaybackQueueTests suites on Mac and in an iOS simulator. In MediaPlayerUITests run testSonoraIsAccessibleBeforeConnectingMusic, testSonoraDemoAlbumAndPlayer, testSonoraNowPlayingRotationAndTrackActions and testSonoraLargeTextPlaybackControls. Repeat the last two tests on an iPhone SE. Review the local-landscape, local-menu and local-large-controls screenshots.

Verify the simulator, macOS and generic iOS builds with Tests/verify_sonora_bundle.py. Run the package tests from Packages/SonoraKit. The demo uses a simulated Pi. Physical audio route selection and installation require a signed device build.
