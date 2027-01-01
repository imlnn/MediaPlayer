# Keep audio delivery independent of the UI

A device running the streaming player reported media service timeouts while preparing a sample cursor. Rebuilding the failed player recovers the queue but cannot keep a busy UI from holding up its own resource loader. A synchronous wait in the player must never depend on the main queue to receive data.

Verify that the real FLAC loader can start and finish a request while the main queue is occupied. Supply an original through the existing authenticated SonoraClient, retaining session identity, range, version and byte-count checks. Serialize access to each resource request outside the UI. Allow independent requests and promptly cancel superseded work without delivering bytes after cancellation. Downloads must still use a file URL. The public SDK interface stays unchanged.

Exercise initial loading, long streams, exact seeking against a local copy, cancellation, refusal, changed versions and replaced sessions. The device timeout is a reason to test this dependency. The stack alone does not establish that it caused every audio interruption.

## Latency after selecting a download

When the current validated file is local, allow AVPlayer to start without any network stall prediction. Keep precise seeking and a direct file URL. The player must bypass remote preparation for this item. In debug builds measure elapsed milliseconds from the player's play request through preparation, audio activation, the play call and the first advancing media time. Emit only durations and source type. Cancel old measurements at a track change, failed start, pause or logout. The first observed media time is a proxy for startup, not proof of audible output.
