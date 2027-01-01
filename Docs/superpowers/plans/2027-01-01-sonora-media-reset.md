# Sonora playback recovery

Implement [playback recovery](../specs/2027-01-01-sonora-media-reset.md) with the existing player and SonoraKit.

- Reproduce a failed engine in SonoraTests. Use the existing system playback double to observe which AVPlayer receives the next start. Verify the iOS reset notification separately.
- Update SonoraPlayer to own replaceable observers and the player. Keep queue and session checks. Rebind SonoraMediaCenter when the player changes.
- Exercise the downloaded, streaming, queue, system command and account boundaries on both platforms. Check a signed iPhone build with the same application identity.
- Exercise the one-second reserve and four-second restart with synthetic AVPlayerItem ranges. Simulate a network disconnect and verify an exact seek on retry. Exercise user cancellation, an old event from the previous item, a missing session and a short fully buffered tail.
- Exercise the offline player with a real generated FLAC and no active session. Force the item error before the player error. Simulate iOS interruption begin/end with a user cancellation and with and without permission to resume.
