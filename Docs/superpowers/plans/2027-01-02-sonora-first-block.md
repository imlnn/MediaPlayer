# Avoid repeated range requests at startup

1. Trace the existing sequence and measure first progress over a delayed transport on the same FLAC.
2. Fail tests on duplicate reads, first-range bounds, and decoding from a single opening response. Check invalidation before delivery, changed versions and cancellation in both packages.
3. Share an immutable, verified opening block between duration parsing and the item loader. Revalidate local session ownership before each delivery from memory and preserve the reader's cancellation and scheduling boundaries.
4. Verify startup traces, decoded audio, interruptions, the packaged SDK, app regression suites and signed build. Publish only tested files.
