# Picking this up

What somebody carrying on needs that isn't in the code. `docs/requirements.md` is all that's wanted, and `docs/roadmap.md` the order. Keep this short and up to date: take things out once they're done.

## Next

1. Signing and notarising, once there's a Developer ID: `scripts/dmg`, then take the words about **Open Anyway** out of the README.
2. The help's pictures are of what `demo-project` makes, with a bass cue stack added: take them again if the window changes much. A test that draws the window draws it in the newest macOS's style, with white blobs for a toolbar, unless the test runner is marked as built for macOS 15 as the app is: `.claude/LEARNINGS.md`, under Drawing.
3. A Lead Vocal split on its own comes out about twice as loud as it is in the Vocals it's part of (fitted on two songs, at 0.50 and 0.52): check with more, then turn it down in `markery-stems`.
4. Try [all-in-one](https://github.com/mir-aidj/all-in-one) against Find Sections: its code and weights are MIT, and it names sections from separated stems, which we have. It would have to be converted to Core ML. SongFormer can't be used, as the MuQ weights it needs are non-commercial.
5. Smaller copies of big videos, and perhaps audio: 1080p HEVC at a low bit rate, with a choice or two.

## Only Gareth can do

- Listen to the demo project before it's published, which 0.3.0 went out without. Then make its zip, put its `sha256` in `DemoProject.swift` and its size in `AppDelegate.swift`, and publish it as `demo-2` with `--latest=false`. Take back what `git log -S"Demo Project…"` shows was taken out: the Help menu's item, the link in the welcome window, and what the README and help say of it with its credits. What to listen for: its sections, cues and mix were placed by measurement and its lyrics found by Whisper, and nobody has checked them by ear.
- Back up the key that signs updates: it's in the login keychain as "Private key for signing Sparkle updates", and lost with it copies of Markery can't be updated.
- Say whether hits and offs are how cue stacks should go to grandMA3: they're the usual way, but he wanted to look at it properly.
- Join the Apple Developer Program: the DMG can't be signed or notarised without it.
- Sample files from LiveEdit and CuePoints. CuePoints only saves once it has been paid for.

`markery.app` is registered with Cloudflare, and the trademark check is done.

To try a real show record without playing it, run `RECORDING=<folder> scripts/swift test --filter aRealShowIsLinedUp` in the package. It prints only counts and times, and leaves files that are still online alone.

To test syncing with Reaper, open a made-up project in a copy of REAPER.app that has an empty `reaper.ini` beside it, which keeps its settings there, and run the tests with `REAPER=<that app>` and `--filter`, one at a time: `theSheetSyncsWithReaper` and `aRealReaperProjectIsTaken`. They remove the markers and tracks that are there.

To test against grandMA3, run the tests with `MASON=127.0.0.1:8089`, `--filter` and one name at a time: they add their own things to the show and delete them, and get in each other's way together.

## Not tried yet

- Missed Hits on a clap, or on a song whose split really lost hits, other than the demo's 20/20. 35 real songs had theirs taken out on purpose: 73% of snares came back with 90% of what was found right, and 68-79% of kicks with 85-88%.
- Listening to what Move Sound does. It was measured on 29 songs each for snares and kicks, with hits hidden cleanly, and came about 12 dB nearer the original. What a split really leaves behind is likely to be rougher.
- Updating Markery itself: a small app with the same Sparkle, key and ad-hoc signature updated, and refused an image and a feed that had been changed. The first real one is from 0.3.0 to the one after it.
- The import and export windows by hand in the app: only the tests, and pictures drawn off screen
- Curves in Premiere and Reaper, or sent live to a real fader: only what's written has been checked. After Effects 27 played one within 0.01% of Markery.
- The show view, waterfall, media manager, lane templates, metronome and cue sheet by hand in the app: only the tests, and pictures drawn off screen. A cue sheet hasn't been printed, and the metronome hasn't been on an output of its own.
- Turning Music down, or pausing it: Spotify has been turned down for real, Music hasn't. A signed app with the hardened runtime needs the `com.apple.security.automation.apple-events` entitlement.
- NDI on another computer or a real screen: only a small receiver on this Mac. A signed app will need the entitlement to load a library signed by somebody else.
- grandMA3's macros from a real console to a Mac: only onPC on the same one, and only through MAson
- Dragging tiles about on the grandMA3 page by hand, and a page on a real console
- Syncing with a real show that somebody has programmed: only made-up tracks
- Syncing with a real Reaper project: only a made-up one, in a copy of Reaper 7.73 with its own settings
- Importing from a real project, or from one that is open in Reaper: only made-up ones
- Lyrics on a whole track (only a minute each of three), in another language, on macOS 15, or downloading a language of Apple's for the first time in the app
- MIDI and OSC cues into another program or a real MIDI device: only the tests have heard them.
- The key it finds, against tracks whose key is known
- Remote control from an actual other computer: only this Mac, by its own network address
- Control from a real MIDI controller, or OSC from another computer or tablet: only the tests have pressed anything
- A long video, or one from a camera or phone. Four made-up 1080p ones at once stayed within 15 ms of the track.
- A show record from another desk, a camera left running by hand, a HyperDeck or OBS. One real one is right: a desk's three files (92 minutes, one stopping early) and a video lined up by sound in 42 s, within 2 ms from start to end, and their timecode split into 19 tracks. A video with several audio tracks only has its first read.
- Fades worked out from the sound, on real stems: only made-up ones, so what counts as holding or gone may need changing
- Comparing real mixes: the tests only have made-up ones. It could be too quick to say something has changed, or too slow.
- Panels in their own windows on a second screen, and dragging one out by hand
- Control from a real console by sACN or Art-Net
- EQ and delay on real speakers: only the tests have measured them
- A real interface with more than two outputs, two real interfaces at once, and unplugging one while it plays: only virtual ones and the Mac's speakers have been joined
- Main's level from a real MIDI fader or an OSC tablet
- Our LTC into a console or Reaper, and reading LTC recorded off a real machine
- Dragging files in from Finder by hand
- The downloaded app on a Mac that hasn't had Markery, and Whisper in it, as it's a program of its own that isn't signed either
- The Mac sleeping part way through playback. Two hours awake had no dropouts: 16 made-up stems and LTC, muted, on a MacBook Pro's own speakers (30 December 2026).
- Following real LTC, MTC or Art-Net: only the tests and made-up timecode have been.

60 of Gareth's real Reaper projects were read without an error, up to 2,998 markers in 62 ms. Ask where they are: they're real shows, so only counts and errors come out of them.
