# Sonora in Trackfold on iOS and macOS

Choose **Sign in to Sonora** on the welcome screen or in the library toolbar. On Mac you can also press ⇧⌘S. Approve access in the Clavis ID browser sheet for [Sonora](https://music.mlnn.me/). It can reuse the browser sign-in. Trackfold keeps its session in Keychain. Signing in, browsing and refreshing leave current playback alone. Apple Music permission is optional. To add Music songs, select **Connect Music Library** from the Sonora account menu or open the Music filter.

The Songs, Albums and Artists views combine both catalogs. Search matches words in the title, artist and album. S3 also supports folder, album artist, genre, label, release year and original year. **All**, **Music**, **S3** and **Downloaded** change the source filter. S3 indicates where a track came from. A checkmark means the original is also available on this device. Choose a song to play. The chosen source builds its own queue. Selecting a Music song pauses Sonora and vice versa. Favorites, playlists, smart collections and tag editing remain Music features. On Mac, the mini player, menu bar and shortcuts control the active source.

## Try without signing in

Choose **Try Offline Demo** from the welcome screen or library toolbar when signed out. Open **Soundcheck**, then **Play Album** to hear *Tide*, an 18-second 16-bit, 48 kHz FLAC. The demo has its own in-memory session, cover and simulated Pi. Download controls stay hidden. **Leave Demo** in the account menu clears this temporary session and its queues.

## Library and queue

Quick Search displays the first 50 results and keeps the full matching selection available for playback. Hold or secondary-click a Sonora song for **Track Info**. During Sonora playback, **Play Next** and **Play Last** place a separate occurrence in the local queue. A track can appear more than once.

In the expanded iPhone player or the Mac library player, open **Track actions** (•••) → **Playing Next**. The number beside each upcoming song tells you which copy you’re choosing. Select a row to start that song on this device. Drag a row to change the order or choose **Remove from Queue** from its context menu. On iPhone you can also tap **Edit** or swipe to remove a row. Editing keeps the current song and playback position. It leaves downloads and the Raspberry Pi queue untouched.

## Raspberry Pi

The account menu offers **Raspberry Pi** only when the server explicitly grants `can_control_pi` for the current session. A listener can stream and download independently. The demo identifies its simulated device as **Demo Pi**.

1. In the expanded iPhone player or the Mac library player, open **Track actions** (•••) beside the title and choose **Play on Raspberry Pi…**. You can also use a song’s menu in the library or send a whole album. Check the selection and current queue in the remote.
2. **Add to Pi Queue** appends the selection. **Play on Pi…** requires confirmation to replace the queue, including queues owned by another player. Selections have a 300-track limit. The current queue and selection together can have up to 2,500 entries.
3. Use the remote to pause, skip, seek or stop. Its queue menu can jump to an occurrence, move it next or remove it. Local playback continues independently. Closing the remote and signing out do not stop the Pi.
4. After a conflict or network failure, check the latest queue before trying again. Commands carry the revision and a request ID. Commands are never retried automatically.

The Pi view, offline fixture and command codec come from [the upstream Sonora work](https://github.com/panandafog/MediaPlayer/commit/78def48). They use the existing `Packages/SonoraKit` package, catalog, Clavis session and audio engine.

## Listening on iPhone

Use the source picker below the search field and the Songs, Albums and Artists menu. Tap a song to start playback. The bottom player lets you pause and skip. Tap the title for seeking, shuffle, repeat and AirPlay. Turn the phone sideways to see the artwork beside the controls. At accessibility text sizes the player keeps a scrollable column. Choose **Track actions** (•••) → **Track Info** to see album credits and audio details without leaving the player. Sonora uses the iOS playback audio session and background audio mode. If audio activation fails, check your output and tap Play to retry. The account menu lets you refresh S3 independently of Music.

Tap the download arrow beside a song or album. Touch and hold a song to see more actions. Open **Downloaded** for offline listening. Use the account menu to sign out and remove local copies. Neither signing out nor deleting a download changes S3.

## System playback controls

Start an S3 song in Trackfold to use the iPhone Lock Screen, Control Center or Mac media keys. The system shows the song, performer, album and available cover. Pause, resume, skip or seek in the same queue as the app. A downloaded song can show its saved cover without a connection.

Switching to Music, reaching the end of the queue, signing out or losing access releases Sonora’s controls. The app only sends display information to the system. The storage location and session stay private.

## When playback is interrupted

If the stream runs low, Trackfold shows **Buffering…** when about one second of continuous audio remains. It resumes automatically after four seconds have loaded or the end of the song is available. If the connection drops, Trackfold can reopen the same queue entry at the last playback position. Press **Pause** to cancel automatic playback.

Downloads play directly from the saved FLAC. After a temporary audio interruption, playback resumes when iOS permits it. If the system resets its media service, tap **Play** to continue from your position. The queue and downloads stay in place.

## Multi-disc releases

Sonora identifies each release by the exact library folder, including when two editions share a title. The Albums view uses album credits and the first available cover in disc order. Song rows and Artists keep each performer. When tags differ, album details use the first populated value in disc order. Unknown years are hidden. The album queue and offline catalog sort by disc then track, with missing disc numbers treated as disc one. Search limits playback to the visible rows. **Download Album** always saves the complete S3 release, even from a search result.

A successful library refresh upgrades the metadata of existing downloads with matching IDs and sizes. It leaves audio untouched. A concurrent transfer must publish the current tags or discard an obsolete version. Offline restarts keep the last saved tags. If a metadata update fails the old copy still plays and a later refresh can retry. Older downloads without these tags still open. Refresh also clears the download badge for a missing or incomplete audio file. Removing an outdated result leaves the current online catalog available. Metadata never crosses catalog folders or offline storage roots.

## Seeking in FLAC recordings

Release the slider to seek to an exact position. Both the streaming item and the offline file use precise timing so a seek in a variable bitrate recording reaches the same audio. Playback still uses authenticated byte ranges for streaming. A downloaded item opens directly from the app’s storage.

## Refresh while listening

When a library refresh succeeds, Trackfold updates titles, performers, album tags and artwork references for all queued copies of each Sonora track. A matching ID and file size keep the current AVPlayer item, time, play or pause state, repeat mode, shuffle order and individual queue positions for duplicates. A removed or replaced track drops out of history and upcoming songs. Playback stops and the queue clears if the current version itself is gone. A network error leaves the existing queue intact. Signing out or losing access still stops playback.

## Listening offline

Select the arrow beside an S3 song or choose **Download Album** in Albums or a song’s contextual menu. Select the progress icon to cancel a transfer. The checkmark menu lets you **Remove Download** without changing S3. Use **Downloaded** to limit the queue to local FLACs. Partial downloads are discarded, so retry after interruptions. An explicit download can continue while you listen to Music in Trackfold. Cancel it with the progress button, or sign out to stop transfers and clear local copies. Transfers end when you quit the app.

The app stores user-requested audio and metadata in its sandbox under Application Support, scoped to the app sandbox and the Sonora origin. File names never come from song titles. No credentials enter these files. The app works with a single Sonora tenant and account at a time. Downloaded music remains available after natural session expiry, including when a session expires between two blocks of an album download. The current partial file is discarded and the remaining transfers stop. If the app asks you to replace downloads during a new sign-in, cancel to keep your offline library. A completed new sign-in replaces those files because the listening API cannot establish that the account is the same. A successful catalog refresh drops copies whose version is no longer listed. Explicit sign-out and access denial clear the offline library. If the OS cannot delete a file immediately, the player blocks restoration for that storage location and retries removal on reopening. Sign out before giving another person access to your device.

## Signing in again

If Clavis cancels or refuses a new sign-in, your earlier downloads stay available. After a successful exchange, Trackfold hides the old files before it saves the new session. If the Keychain write fails, Trackfold attempts to restore those files and their covers. If the app quits during that transition, the next launch keeps the old library hidden and retries removal. A sign-out or a server denial of the current account still removes downloads.

## Album covers offline

A download saves one image per release, even when each song has its own cover ID or only a different song carries a picture. The first available picture in disc order appears in the library and player. Trackfold saves a thumbnail with a maximum edge of 512 pixels under the download root. Browsing an unsaved release uses memory only. Downloading several songs from one album shares the request. Cover failures leave the audio available and a later view can retry.

Reopening offline or after local session expiry uses only saved images. When online, the player shows a saved thumbnail first while checking for a replacement. The first view after a catalog refresh updates the thumbnail, including for previous downloads and a replacement folder image with the same track ID. A transient failure uses the existing thumbnail. Removing the last download for a cover removes its file. Changing the cover ID retires the previous image. Sign-out or an explicit access rejection clears the store. Late replies cannot restore removed images or leak into another session.

After a successful refresh, Trackfold checks saved releases in the background. Missing or unreadable thumbnails, including a new cover selected in the web player, are fetched once per artwork ID, even if the album stays closed. An existing image for the same ID needs no background network request. A visible row and a background repair share a pending request. Returning to the original in Sonora restores its thumbnail or removes the image when the original has none. A failed transfer can retry on the next refresh without downloading audio again.

The repair pass belongs to the current catalog and account. A newer refresh cancels the previous pass. Removing the last local copy, going offline, losing access or signing out blocks late writes. Each store keeps its own thumbnails. Playback and browsing can continue while the server is sending a picture.

The player retains up to 128 recent thumbnails and 32 MiB of encoded images for the current catalog. It evicts the least recently used images first. An evicted thumbnail saved during this refresh can be read from disk without a repeat request. Reopening the app or refreshing the catalog starts a new cache.

## Building and tests

Use Xcode 26 or newer. Open `MediaPlayer.xcodeproj`, choose the **MediaPlayer** scheme, then select **My Mac**, an iOS 26 simulator or your iPhone. The minimum OS for the app is 26.0. The test target uses iOS 26.5 or macOS 26.3. Install an iOS simulator runtime in Xcode Settings → Components to build the iOS asset catalog and run simulator tests. Select your Apple development team for device signing. The fork uses `me.mlnn.TrackfoldSonora`. Do not use the upstream signing profiles.

Both platforms use the shared local package in `Packages/SonoraKit`. The app uses Trackfold’s existing TagLibSwift dependency on Mac. The `me.mlnn.music` callback is registered in `MediaPlayer/Info-iOS.plist` and `MediaPlayer/Info-macOS.plist`. Avoid installing two builds that register the same callback on one device. The Mac sandbox allows outgoing connections. The app never needs an S3 key or a client secret.

Run **SonoraTests** and **SonoraIntegrationTests** in MediaPlayerTests with the selected destination. The fixtures use a fake source and temporary files. Run the iOS launch test on a fresh install with no saved session. The package and configuration checks run from the project root.

```sh
swift test --package-path Packages/SonoraKit
python3 -B -m unittest discover -s Tests
python3 -B Tests/verify_sonora_bundle.py /path/to/Debug/Trackfold.app
```

For a device check, sign in without Music access, play a song, lock the screen and switch to an available AirPlay output. Download an album and relaunch offline. Check that the cover and track order persist. Sign out and confirm that the local library has been removed.
