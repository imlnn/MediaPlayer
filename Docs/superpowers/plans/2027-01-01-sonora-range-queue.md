# Independent FLAC range delivery

- Start an asynchronous read of a generated FLAC while the main thread is occupied. Check completion with a time limit and release the main thread even on failure.
- Move the delegate and each AVFoundation response to a private serial queue, and keep asynchronous network work cancellable. Reuse SonoraClient for all version and account checks.
- Verify the client and integration packages, a signed device build and the physical device when available.
- Check that downloaded items are eligible for immediate local playback. Check diagnostic phase timing in a development build with a generated FLAC, without track or account details.
