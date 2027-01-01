# Playing a Sonora track in Trackfold

The local iPhone or Mac player starts by default. Opening a menu, rotating, reading Track Info and inspecting the Pi must keep the queue, playback position and play/pause state. The system audio route picker remains directly accessible.

On iPhone the expanded player uses the web player's arrangement. In portrait show large artwork, title, artist, album and the local source and FLAC format above the seek bar. In landscape with normal type put artwork beside the song and controls so that the title, position, previous, play, next and close controls are available without scrolling. Keep interactive controls at least 44 points high. Support multiline labels and scrolling when an accessibility size needs the extra space. The layout must use the existing player and artwork cache.

In the iPhone player and Mac library player, the current song has a menu named **Track actions**. **Track Info** opens the same details as in the library. **Play on Raspberry Pi…** requires the current Pi permission. In the demo this is **Play on Demo Pi…**. Opening the menu sends no command. Choosing the Pi opens the existing remote with a proposal for the selected song. Only a separate confirmation replaces the queue. Cancelling leaves local playback undisturbed. Dismiss the remote if its controller goes away. A stale selection must never migrate to another session. Listeners and offline sessions have no remote control.

Verify with the isolated demo, a paused track and a rotated iPhone. Inspect both orientations, the track details, the proposed song and the unchanged local player on dismissal. Use the existing listener, stale-command, sign-out and queue tests to check access boundaries on iOS and macOS. No live Pi or personal credentials are required.

## Larger text on iPhone

With the largest accessibility text size the song title grows, and the player can scroll vertically. A listener must be able to reach Track actions and the whole transport row. Shuffle, previous, play, next and repeat must fit horizontally and remain reachable without a sideways gesture. Restrict scaling only on icons if needed. The user's text size applies to track names and descriptions.

On iPhone SE at the largest text size, the five transport symbols need distinct silhouettes with at least four points of visible separation. Keep the ellipsis inside its circle with a four-point inset on each side. Preserve the 44-point target size. Check the rendered result as well as accessible button frames because a symbol can draw beyond its hit area.
