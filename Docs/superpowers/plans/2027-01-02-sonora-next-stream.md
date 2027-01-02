# Reduce the network wait between Sonora tracks

1. Measure the baseline with a delayed test transport and a real, muted AVPlayer. Fail application tests for preparation, single-use transfer and a late end event while paused.
2. Keep one cancellable task scoped to an upcoming queue entry, using the existing authenticated source. Leave current playback in control until a transition is requested.
3. Recheck access and local availability at handoff. Discard invalidated work, cancel pending reads on pause and use the normal path after transient failures.
4. Verify the app suites on macOS and iOS, compare the same transition traces, check the signed device build and preserve local signing changes.
