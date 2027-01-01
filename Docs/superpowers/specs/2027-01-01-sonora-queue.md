# Playing Next for local Sonora playback

In the expanded iPhone player and Mac library player, Track actions → Playing Next opens the queue used by Play Next and Play Last. It shows the current cover, song, artist, position and total, followed by numbered upcoming songs. Repeated songs have distinct positions and accessible names. Keep the current song visible when there are no more entries and explain what the repeat setting will do.

Opening or closing the sheet, dragging upcoming rows and removing them preserve the AVPlayer item, time and play or pause state. The system media controls get the new count and Next availability. Selecting a future occurrence starts it on this device using the existing offline and streaming path. A failed start follows the player’s usual error handling. The current item and history cannot be moved or removed here.

PlaybackQueue owns order, occurrence IDs, shuffle and repeat. SonoraPlayer must reject callbacks for an older version of the queue, including after a jump, an edit, automatic advance, refresh, a switch to Music or account replacement. Even reusing the same track and occurrence IDs must not allow cross-session edits. A double tap on a row must start it only once. The UI follows the live queue and closes on loss of the active source. No Pi permission is needed. No Pi commands, S3 writes or new persisted data are involved.

The iPhone sheet can expand from half height. Keep the sheet opaque under the rows so artwork, transport icons and the gold Play button do not show through the song list. Inspect both appearances with the three-song Soundcheck queue on an iPhone 17. The empty space between a title and its duration should have a uniform background.
