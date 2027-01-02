# Streaming startup

1. Trace byte ranges from initial request until a real player advances with an isolated, delayed fixture.
2. Reproduce the blocked startup in both packages and verify current Trackfold behavior on demo playback before changing it.
3. Add opt-in sequential playback with precise end and an exact seek handoff tied to the same stream identity. Enable it only when Trackfold starts a stream from zero.
4. Exercise failure, fallback, cancellation, changed identity, queue and system controls. Repeat measurements and verify the app and SDK distribution.
5. Reproduce eager open-ended reads on a fast transport. Bound read-ahead after the initial burst and remeasure delayed and fast starts before delivery.
