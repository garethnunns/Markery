# Learnings

What macOS, Core Audio, Swift and other programs have surprised us with. Add to it whenever they do, with how it was seen.

## Audio

- A device can skip without us being late. The first minute played on the MacBook Pro's speakers (M1 Max, macOS 26.7.3), beside a second player on another device, had one overload and one skip, with our longest render at 1.1% of its time. Four runs since on the speakers alone had none. The cause isn't known: `playback-soak` prints when a fault happens, so note it here if it comes back.
- LTC can be worked out from the position alone: the correction bit (59 at 25 fps, 27 at the rest) keeps the number of ones even, so each frame starts the same way up. No state means a jump or loop is right from its first sample.
- `ExtAudioFile` converts sample rates as it reads, but starts its filter again after a seek. Loop points are tested to the sample only for files at the engine's rate.

## Drawing

Measured with `timeline-spike`: 16 waveforms and 2,000 markers, 1600 by 860 points, on a 120 Hz display. Core Animation layers are enough, with no Metal: 3,602 frames and none late.

- Draw tiles into an `IOSurface`, not a `CGImage`: Core Animation copies a `CGImage` on the main thread the first time it's shown.
- Freeing a thousand surfaces at once held the main thread for 17 ms. Let go of a few a frame, on another queue.
- Keep the old zoom's tiles on screen, stretched, until the new ones are all ready, and draw the next zoom as it comes near. Swapping at once left 5% of tiles blank.
- Use the same layers again rather than adding and removing them, and give tiles on screen priority over those nearby.

## Swift

- With only the command line tools, `swift test` can't find `Testing` until its framework folder is on the search paths. `scripts/swift` does that.
- `#expect` on each sample of a buffer is very slow, more so under a sanitiser. Compare the buffer, then `#expect` once.
- The sanitisers run on an optimised build (`-c release -Xswiftc -enable-testing`): most of their time was the tests' own unoptimised loops.

## grandMA3, through MAson

MAson's own `.claude/LEARNINGS.md` has grandMA3's quirks. What markery has needed of it:

- MAson 0.5.0 can't add an event to a timecode track with no events yet ("record one in grandMA3 first"), and adds them one request at a time.
