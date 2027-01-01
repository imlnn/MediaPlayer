# Downloaded playback latency

1. Measure the first advancing media time and compare PCM at known offsets against a reference FLAC.
2. Run regression tests against the current app. Require a transition on the first nonzero seek with unchanged queue, command owner and pause state.
3. Isolate sequential start inside SonoraPlayer. Revalidate the local item before switching to precise timing. Never change streaming semantics or call the network in the switch.
4. Repeat the tests with the original SDK, check the device builds and retain the timing evidence without private recordings or account data.
