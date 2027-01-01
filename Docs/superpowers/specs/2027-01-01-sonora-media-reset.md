# Restarting Sonora playback after loss of the media service

A physical iPhone fetched partial FLAC responses, lost its connection to the media service and reported AVPlayer failure -11819. The next selection got its headers but could not start a new stream. Replacing just the item leaves a failed player unusable.

After AVPlayer fails, or iOS reports a media services reset, release system commands, retire the player and its subscriptions, invalidate outstanding item loads and display a retry hint for the active Sonora item. Keep the queue, selected occurrence, playback mode and offline library. Never play spontaneously. On a user Play or new selection, configure audio again and bind the media controls to a fresh player. Ignore duplicate events, old commands and late loads, including across source and account changes. Preserve local mute and volume. A normal pause keeps its original player and time.

Start network FLAC promptly with a short preferred forward buffer. Retain the existing verified ranges, precise seek timing and download behavior. Use fixed, non-identifying messages for player failure and advancing playback time in development builds. No token, title or URL may be logged. Confirm two identical queue entries, loss of a running player, an immediate tap before observer delivery, cancellation during preparation, logout and normal replay. Verify the signed build and run the iPhone flows before publishing.

## Brief loss of connection

Use the continuous playable interval at the playhead. Disconnected ranges after a gap do not count as buffered audio. Hold a playing remote item when about one second remains and the track is not completely buffered. Display buffering and preserve the user's intent to play. Resume automatically at four seconds of buffer or as soon as the remainder of a short song is available. Avoid hovering between pause and playback, pausing downloaded originals, and stopping at natural end.

A transient network failure that ends an item requires a fresh range request. Reopen the same version on the working player at the last media time with backoff. An aborted start may also retry. Keep the queue occurrence, controls and display. A manual pause, remote Pause, new track, source change, explicit rejection or sign-out wins over a pending retry. Never treat a refusal or a changed version as a connection loss. After a media service reset keep the checkpoint for user-initiated replay on a fresh player.

## Downloads and audio session interruptions

A downloaded song must open from the validated file even with the account offline. When the media service fails before the player status changes, keep the file and checkpoint and do not diagnose a corrupt download. On explicit Play, use a fresh player to seek in that same file. Assert real FLAC playback advances without any stream preparation. Normal iOS audio interruptions are different. Pause, then automatically resume the same item only when iOS sends shouldResume and the user still wants playback. Do not restart after a deliberate pause, change of source, sign-out or a reset.
