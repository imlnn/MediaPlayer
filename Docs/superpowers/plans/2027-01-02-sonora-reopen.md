# Reopen a pinned FLAC stream

1. Reproduce the current behavior with an 18-second outage, two equal-length versions and an unchanged recording. Track the checkpoint and each subsequent request.
2. Exercise an interrupted retry, explicit refusal, version and account replacement, cancellation, and a manual restart. Confirm failures before implementation.
3. Share a small, authenticated range check between both SDK packages. Pass the original stream across Trackfold's retry loop.
4. Verify precise audio, automatic continuation beyond the original buffer, downloads, the packaged SDK, simulator playback and local installer.
