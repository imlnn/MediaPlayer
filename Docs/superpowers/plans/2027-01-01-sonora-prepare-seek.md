# Preparing a local seek

1. Measure the first seek on long FLACs. Compare the time to resumed playback for different AVFoundation properties.
2. Exercise the current slider callbacks in the player tests. Reproduce the delay in preparing a precise item and a stale release across duplicate songs.
3. Start optional preparation at drag begin. Associate slider callbacks with the active playback request. Preserve exact seeking and existing player ownership.
4. Verify the player, queue, controls and simulator flows on the selected build. Check the signed application and the release artifacts.
