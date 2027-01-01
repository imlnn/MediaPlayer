# Preparing the first seek in a downloaded track

In the sequential player the first nonzero seek opens a precise FLAC item. At high bitrates the media clock took several hundred milliseconds to resume after releasing the slider. Measuring only the seek completion handler missed most of the delay. Loading the time range of the audio track on the same asset in advance reduced the delay. Loading the duration of the entire asset did not.

Start preparing the precise local item when someone starts dragging the position slider in Sonora. Until release, the current decoder keeps its position, rate, output and queue. Never preload during ordinary listening, on a stream, on the Raspberry Pi, or when precise timing is already active. The shared playback slider must keep its existing behavior for other sources. Keep the system transport and accessibility actions usable without a prior drag.

Use the precise item on release, even if preparation is still underway. Repeated starts share one item. Do not wait on the main thread. A preparation failure is optional and must leave the existing exact seek available. Recheck the file at commit time, including replacement with the same byte count. Preserve a manual pause during the drag. Seek to zero retains sequential playback. No write, credential, network request, second player or durable index is needed.

Tie each slider to its playback request. A release from a previous occurrence of the same recording, replay, logout, source change, interruption of media services or retry must not seek another item. Queue edits that leave the currently playing item alone must keep the slider usable. Retire preparations on stop and source or account changes. A delayed result must never displace a newer one. Keep prepared items private to the player.

Use the existing test model with generated FLAC, the real decoder, repeated queue entries, user and system controls, and independent stores. Verify the actual slider on the iPhone simulator. Compare advancing playback after release on identical files with and without preparation. Retain the timing evidence separately from deterministic CI assertions.
