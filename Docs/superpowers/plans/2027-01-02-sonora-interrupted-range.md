# Interrupted FLAC reads

1. Trace range offsets and the playhead with a synthetic intermittent transport. Reproduce the dropped request in the SDK and the waiting state with Trackfold.
2. Verify the limits on cancellation, account, version, denial and retry count against the existing API.
3. Reuse the range validator and a single retry loop. Enable bounded recovery for the asset loader only.
4. Repeat the outage experiment and run regression tests on the app and both SDKs. Validate the signed device build, the packaged SDK and the published fork.
