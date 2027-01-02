# Learnings

What macOS, Core Audio, Swift and other programs have surprised us with. Add to it whenever they do, with how it was seen.

## Audio

- A device can skip without us being late. The first minute played on the MacBook Pro's speakers (M1 Max, macOS 26.7.3), beside a second player on another device, had one overload and one skip, with our longest render at 1.1% of its time. Four runs since on the speakers alone had none. The cause isn't known: `playback-soak` prints when a fault happens, so note it here if it comes back.
- 30 minutes of 16 stems and LTC, on the same speakers with the main thread blocked, had no faults, and the longest render took 2.4% of its time. grandMA3 onPC and builds were running beside it. An interface with more than two outputs is still to be tried.
- LTC can be worked out from the position alone: the correction bit (59 at 25 fps, 27 at the rest) keeps the number of ones even, so each frame starts the same way up. No state means a jump or loop is right from its first sample.
- `ExtAudioFile` converts sample rates as it reads, but starts its filter again after a seek. Loop points are tested to the sample only for files at the engine's rate.

- LTC has no checksum, so a click can turn a frame into a different, valid one. `TimecodeRun` only believes a frame that follows on from one beside it.
- The label in LTC can't tell 23.976 from 24, or 29.97 without drop from 30. Only how long the frames take can.

- Core Audio starts playing some tens of milliseconds after it's told to, the same each time once the output is open. `TimecodeFollower` learns how long, and is within 7 ms of the timecode after one or two starts.
- A thread that sleeps until the next timecode message was 5 to 9 ms late under load. With the real-time policy (`thread_policy_set`) 99% were within 0.3 ms, and the worst 1.7 ms.
- The engine says where it will be a little before that's heard, so what follows it has to wait for the moment it names, or the first message of each start is lost.

## Drawing

Measured with `timeline-spike`: 16 waveforms and 2,000 markers, 1600 by 860 points, on a 120 Hz display. Core Animation layers are enough, with no Metal: 3,602 frames and none late.

- Draw tiles into an `IOSurface`, not a `CGImage`: Core Animation copies a `CGImage` on the main thread the first time it's shown.
- Freeing a thousand surfaces at once held the main thread for 17 ms. Let go of a few a frame, on another queue.
- Keep the old zoom's tiles on screen, stretched, until the new ones are all ready, and draw the next zoom as it comes near. Swapping at once left 5% of tiles blank.
- Use the same layers again rather than adding and removing them, and give tiles on screen priority over those nearby.

- Several interfaces play as one through a private aggregate device. It's made in about 20 ms, its outputs come in the order the devices were given, and each device keeps its own sample rate, with macOS converting for the ones that aren't the clock's. Two pairs played for 0.7 minutes with nothing dropped, one of them at 44.1 and 48 kHz. A private one is still listed to the app that made it, so `AudioDevice.all` leaves ours out.

## The app

- `NSWindow` answers `undo:` and `redo:` itself, though no header says so, and it comes before the window's controller and delegate. The menu's Undo never reached the project until `PlayingWindow` took them over. Tests of a menu item send its action from a view, up the responder chain, rather than calling what it ends in.
- SwiftUI's `dropDestination` only takes drops on what its view draws. On a `ContentUnavailableView` that was 400 by 200 in the middle of the window, so give it the whole space and a `contentShape` first. `DocumentTests` drops files on the real window, as AppKit would.
- A drop is accepted before its files are handed over, so what it starts hasn't started yet when `performDragOperation` returns.
- A menu takes the key of an item that's turned off, and does nothing with it. A shortcut with no modifier (Space to play) has to be passed over in the menu bar's `performKeyEquivalent` while text is being typed.
- `actool` turns an Icon Composer `.icon` into both `Assets.car` and an `.icns`, from the command line, so the app needs no Xcode project.
- System Events only lists windows on the Space in front, so a script that drives the app loses it when somebody changes Space, and its keystrokes go to whatever they're using.
- An `NSView` isn't clipped to its bounds unless `clipsToBounds` is set, so a timeline scrolled along draws over whatever is to its left.
- Stroking one path made of 2,000 small shapes took 200 ms. Drawing the shape once to an image and stamping it took 26 ms, and `drawsAsynchronously` moves that off the main thread.
- `open -n -g -a Markery.app --args -colouredWaveforms YES` tries a setting without saving it, and doesn't take over the screen.

- `open -a` with a path to one build goes to whichever copy is already running, the installed one included. `-n` starts the one that was asked for.
- SwiftUI has a `Section` and a `TimelineView` of its own, so ours are `SongSection` and `TimelinePart`.

- A `Canvas` in a `TimelineView` isn't drawn again when only what its closure works out has changed: the playhead stood still until it was paused. It's an `NSView` with a display link now.
- `NSApplication` has a `showHelp:` of its own, and is asked before the app's delegate: a menu item with that action says "Help isn't available". Don't give the delegate a method the application already has.
- A `Form` with `fixedSize` in a popover is as tall as what's in it, even past the screen, and then can't be scrolled to its end. `scrollsPastScreen()` holds it to the room there is.
- A SwiftUI `.toolbar` takes ten items at most. The eleventh is "extra argument in call", nowhere near the item: put two in a `ToolbarItemGroup`.
- Text that changes in the toolbar, as a SwiftUI view, lays out the toolbar and the window each time. A clock 30 times a second took over a whole core, and 5% as an `NSView` that's always the same size. Measure with `getrusage`, and `sample` to see where it goes.

- A text field that appears in a SwiftUI `List` doesn't get the keyboard if `@FocusState` is set in its `onAppear`: the list keeps it, and as the field has no border it looks as if nothing happened. Set a moment later, it does.

## Swift

- GitHub's Swift (6.3.3, in Xcode 26.6) crashes on a method given straight to a `Binding`: `set: setTimed`. A closure, `set: { setTimed($0) }`, is fine, and Xcode 27.3 takes either. The crash names no line, only the file and a kind of function (`SbScA_pSg` is a `Bool` and an actor), so look at `gh run view --log-failed` after each push.
- With only the command line tools, `swift test` can't find `Testing` until its framework folder is on the search paths. `scripts/swift` does that.
- `#expect` on each sample of a buffer is very slow, more so under a sanitiser. Compare the buffer, then `#expect` once.
- The thread sanitiser crashed once (29 December 2026, one run in about twenty beside two other test runs): `SEGV` in `memmove` while a test joined two arrays, at the start of a block of the sanitiser's own memory that was mapped and writable again by the time of the crash report. 12 more runs with it and 25 with the address sanitiser were clean, so it looks like its allocator and not ours. If it happens again with anything of ours in the trace, look harder.
- The sanitisers run on an optimised build (`-c release -Xswiftc -enable-testing`): most of their time was the tests' own unoptimised loops.

## Finding the tempo and transients

Measured on 23 of Gareth's own Reaper projects, against the tempos and markers in them:

- The BPM is right on 22, and the last has a second tempo in its project that its music doesn't change to. The bars start in the same place on 15.
- Going by when each transient starts, and not by frames of a spectrum, is what makes the BPM exact: how well the transients line up with a tempo is a sharp peak over a whole track.
- Following beat by beat gets lost in breakdowns. Whether a track is steady is judged 10 seconds at a time, and a stretch that no tempo fits says nothing.
- Stems are mostly cut from the start of a bar, so when 0:00 is on the grid it's nearly always a beat, and mostly bar 1.
- In most tracks, over 90% of the markers put on a drum by hand have a transient within 30 ms, mostly about 2 ms away. In two it was half or fewer, and why hasn't been looked into. On the drum's own stem there are few others. In a mixed kit the lows alone find the kick, but nothing as simple finds the snare.

## Hits that a split has lost

Tried on 35 real songs, by moving three hits in ten or so out of the drum's stem and into the rest.

- One average shape for a drum's hits finds half of them with 19 false ones a minute: a snare's stem often has a clap or a rim in it as well. Being like the nearest 8 of its hits, and unlike the nearest 8 sounds between them, does far better.
- How those, and the level, are weighed up has to be learnt from each song. Then one cut suits them all.
- Where in the bar the hits usually fall doesn't add anything once that's done.
- A breakdown with no drums has sounds there's been nothing to compare with, such as a fast synth, so a part that's busier than the drum ever is gets marked down.
- A snare is found better without the kick, the bass and the voices in the mix, and a kick with all but the voices.

## Models for splitting stems

- After the models have finished, making a FLAC of each stem and looking through it takes about 1.5 s for four minutes: 16 s for 11 of them one after another, which looked stuck at 100%. Four at once takes 4.6 s, and it has its own share of the bar.
Read from their own pages on 29 December 2026. Copies elsewhere are often labelled MIT when the original isn't.

- A FLAC of fewer than 4,608 samples, written with `AVAudioFile`, can't be opened again.
- With 8-bit weights it's 192 MB for 14 stems, or 96 MB zipped, and each stem is 33 to 43 dB above the difference from 16-bit. Stems a track hasn't got came out at least 51 dB under the track, and real ones no more than 33 dB under, so the line is at 40. Stems peak at up to 1.17, so they're turned down to fit 24-bit FLAC, and their level is turned up to match.
- MVSEP's 53-stem model runs in Core ML (`../markery-stems`): on an M1 Max with 32 GB the GPU does 10 seconds of track in 0.65 s, and about 0.02 s more for each stem, with a peak of 1 GB. A minute into 14 stems, each piece overlapping half the next, took 13 s. The trunk is 51 MB and each stem 24 MB, in 16-bit, and within -58 dB of the original.
- Splitting sits at 0% for about 10 seconds as it starts: 1 to 2 s to load the models, then 8.5 s on the first piece while the GPU gets each ready. It's the same each time, so the app says it's getting ready.
- The same model in PyTorch on the Mac's GPU took 38 GB of memory, swapping, and 38 s for 10 seconds of track. Don't run it like that: Core ML, or the CPU for a few seconds of sound.
- A click on a view that has no use for the keys doesn't take them from a text field, so `PlayingWindow` does.
- Demucs: the code is MIT, but its author says the licence of the weights "is not clear" and that they can't grant one. The six-stem one (guitar and piano) is probably non-commercial. The MIT tag on their Hugging Face page has been taken off. Not to be shipped.
- Spleeter: Deezer's paper on it says the code and the trained models are both MIT. Two, four or five stems: vocals, drums, bass, piano and other. It's from 2019, and doesn't sound as good as Demucs.
- Open-Unmix: the best weights (`umxl`) are non-commercial.
- LarsNet, for kick, snare, toms, hats and cymbals, is reported as non-commercial, and DrumSep has no licence written down. Neither has been checked at its source.

MVSEP, read on 30 December 2026:

- Its "BS Roformer Multi" is BS-Roformer-SW, for vocals, bass, drums, guitar, piano and other: 14.11 dB on drums, against 12.04 for Demucs. DrumSep then splits the drums, with a choice of about ten models. Some of the models are its own, and can't be downloaded.
- BS-Roformer-SW's weights are said, by somebody who knows who shared them, to be Apple's own from Logic Pro (Music-Source-Separation-Training issue 248). Never to be shipped, whatever a copy's label says. The MDX23C DrumSep's copies say both MIT and CC BY-NC-SA.
- **Its 53-stem model is MIT**: `mvsep_mega_model_bs_roformer_53_stems_v1.ckpt`, in release v1.0.21 of ZFTurbo/Music-Source-Separation-Training. Its author says so in issue 245, for commercial use, converting and passing on, "as is", and that they don't hold the copyright of all the audio it was trained on. It has kick, snare, toms, hh, bass, guitar, keys, piano, synth, lead and backing vocals. 1.37 GB, but most of that is a part for each stem: with five it's about 180 MB. The author says a stem can be weaker than from a model made for it.
- The same author's 4-stem BS Roformer (v1.0.12), SCNet XL IHF (v1.0.15) and SC-Former Small (v1.0.24, 40 MB) are MIT too.
- **SubRoformer**, from its own authors on Hugging Face, is MIT for the weights in so many words: 4 stems at 48 kHz, 11.9 dB on drums, about 200 MB, with a Core ML version. It was trained on MUSDB18-HQ, which is for non-commercial use, among others.
- A fork on GitHub doesn't copy release files, which is where weights are. Copies of the two worth using are on Gareth's Mac in `~/Library/Application Support/Markery models`, with checksums and what was said about the licence.
- It has an API, with a token for each account: https://mvsep.com/en/full_api. Its terms let results be used commercially by somebody with the rights to the music, and models that don't allow that aren't in the API. `is_demo` publishes the result, so it's always sent as false.

## Drawing

- SF Symbols has no drums, so `StemIcon` draws the snare.
- An `HStack` with a frame of its own round nothing (an empty `Group`) has nothing to stretch, so what's beside it ends up in the middle.

- **How controls look goes by the SDK the running program says it was built with**, and for a test that's the test runner, not the app. To draw a window as the app does, copy `swiftpm-testing-helper`, mark the copy with `vtool -set-build-version macos 15.0 15.0 -replace`, sign it with `codesign -f -s -`, and run the test bundle with that.

## Names in marked-up projects

- 60 real Reaper projects tend to have a lane called Master for the cue list, and one for each drum with the same name on each hit: a prefix for the track, then the drum, then what kind (`AB_Snare-Build`). `sortByName` turns the first into sections and the rest into lanes with nothing for a name: 31,348 of 32,091 markers.

## Reaper's project files

Worked out from Reaper 7.73's own files, and by opening ours in it:

- `PT <time> <bpm> <shape> <signature> <selected> <flags>`: BPM is always in quarter notes, so 6/8 at 134 dotted crotchets isn't 134 here. Shape 0 ramps in a straight line over time, as `TempoMap` does, and 1 holds. A signature is `beats + 65536 * unit`, and needs flag 1. It starts a new bar wherever it is.
- `PROJOFFS <seconds> <bars>` is the time and bar at the start. `TIMEMODE`'s fourth and fifth words are the frame rate and drop frame, with 29.97 drop written as `30 1`.
- `MARKER <id> <time> <name> <is region> <colour> 1 B "" 0 <lane>`: the lane is the tenth word after `MARKER`. A region is two lines, the second with its end and no name. `RULERLANE`'s flag 4 is where new regions go and 8 where new markers go.
- Marker colours are `0x1RRGGBB` and a track's `PEAKCOL` is `0x1BBGGRR`.
- A name goes in whichever of `"`, `'` and `` ` `` it doesn't have in it. With all three, Reaper changes the backticks.
- An item with no source is an empty one, and shows its `<NOTES` lines, each starting with `|`.
- A Reaper started with its own `-cfgfile` still loads the plugins in `/Library/Application Support/REAPER`, and macOS asks about the ones it doesn't trust.

## Making smaller videos

- **`AVVideoQualityKey` works for HEVC** on Apple silicon, and spends what the picture needs: at 0.5 and 1080p, 10 seconds of a plain test picture was 3.7 MB, a detailed one 7.2 and a grainy one 10.2. 0.6 was more than twice that on the last two for very little. A fixed rate of 4 Mbit/s took 6.3 to 6.6 MB for all three.
- **10 seconds of 4K50 ProRes takes about 2.3 seconds** on this Mac.
- **Apple Lossless starts where the sound does**, where AAC in a `.mov` can start late for `ExtAudioFile`. Made from 24-bit sound, it comes back to the bit.
- **`AVAssetWriterInput` throws an Objective-C exception**, which ends the app, if it's asked to compress more than two channels without an `AVChannelLayoutKey`. Passing the samples through needs no layout.
- **Colour carries over by itself**: an HLG video comes out marked as HLG. An input's `mediaTimeScale` has to be set to the source's, or the times are rounded to 600ths.

## CuePilot, through its CueApp server

None of this is documented. It was read from CueApp's own page (`/cueapp/index.html`, version 4.3.7) and tried on one real project.

- CuePilot shows a bar's part and its text together, so Verse with the text Verse 2 reads Verse Verse 2. Only the 2 goes in the text.
- CueApp Server needs a MINI, PRO or MAX project. A SOLO one can only give a file.
- **One address answers everything**: a POST of JSON to `/editor/ajaxMessage.php` on port 3000, with what's wanted in `mtype`. `getState` and `loadEntry` only read. `executeTransaction` writes, so Markery never sends it.
- **`getState` answers 500 without a `state`** that has a `project`, `rundown` and `item` in it, though they can all be empty. It answers with the ids of those that are open, and where it's playing.
- **`loadEntry` gives one thing and what's in it**: a project's rundowns, a rundown's items, an item's tracks. CueApp takes a project offline by walking all of them, and so does Markery. 225 items were 35 MB and took under three seconds, one at a time.
- **It gives all the mixes and rundowns**, not only what's chosen, and does for a project that has expired.
- **Text is percent-encoded**, even names.
- **Times are whole milliseconds** from the start of the item, so 59 frames at 30 is 1967. `TCOffset` is the start timecode, in milliseconds too.
- **Bars are rounded to frames** if they were placed on them, so their lengths go up and down by one.
- **A cue's id is the same in each copy of its rundown**, so it's only one of a kind inside an item.
- **A mix is called Vision** whatever it is: its name is in `label`. A notify track's is too.
- **A `.cue` file is JSON** (8.5.2), with an entry for the project, the rundown, the item and each of its tracks. Each entry's `content` is what the server answers, as JSON in a string. An entry's id starts with the ids of what it's in, as in `/project/rundown/item/track/`, and each part is five letters and numbers.
- **A file of a project, a rundown or an item has the same entries.** They differ only in `EntryId`, which is the one that was exported.
- **A bar says which part it's in by its place in the project's list** (`idxPart`), and a part's name can't have a number. A new project's list has 18, from Intro to Other. `idxSignature` is the beats less one.
- **`TCOffset` is -10101010101010** when there's no start timecode.
- **A media track has the recording's whole path** on the computer that added it.
- **Its CSV of a mix says `CAM05`** and leaves out the frame rate. Times match the server's to the frame.

## Scripts in an open Reaper

- An open Reaper runs a `.lua` file it's asked to open, as a document would be (`open -g -a REAPER script.lua`, or `NSWorkspace`), straight away, without asking, coming forward or adding it to its actions. Its web interface can read markers but can't add one.
- With two open, the path of the app says which gets it, as both have the same bundle id. A copy with a `reaper.ini` beside it keeps its settings there, which is how to test without touching anyone's own. It asks for an audio device unless `coreaudiooutdevnew` is set.
- Markers and regions keep their `GUID` when they're changed, moved, saved and undone. What `EnumProjectMarkers` calls an index is the number that's shown, and can be shared.
- `AddRegionOrMarker` (7.72) answers with the marker, which `I_LANENUMBER` can then be set on. Setting `RULER_LANE_COUNT` adds lanes. An empty project has two without names: the first is for regions and the second for markers (`RULER_LANE_DEFAULT`).
- `Main_SaveProjectEx` with no options saves a copy of the project as it is, unsaved changes and all: it's still unsaved and still has its own file. The copy has the whole path of each sound.
- `Undo_BeginBlock2` and `Undo_EndBlock2` make all of it one step, new lanes included.

## grandMA3, through MAson

- An off cue that's empty leaves the hit before it up, unless its `Release` is on. Then it goes over the off cue's own out fade: neither its in fade nor the hit's fades count.
- A name loses its `$ & * , . ; ? \ ^ { | } ~`, and ends at a `"`, without saying: cues, sequences and timecodes alike. What's looked for by name has to be written the same way (`GrandMA3.tidy`), or a track with a comma in its name is added again each time it's sent.
- A macro sends OSC with `SendOSC "Markery" "/markery/play,i,1"`: the line's name works as well as its number, and without a type and value it answers OK and sends nothing. The line needs `SendCommand` on. While grandMA3's own network interface has no link it answers `Failed`, even to 127.0.0.1. MAson's LEARNINGS.md has the rest.
MAson's own `.claude/LEARNINGS.md` has grandMA3's quirks. What Markery has needed of it:

- 0.5.0 can't add an event to a timecode track with no events yet, or rename a cue. The version after it can, and takes a sequence with its cues (`POST /sequences`), a timecode with its offset and slot (`POST /timecodes`), and a track's events as a list, so a track is about four requests: 200 cues took 0.25 s and 500 events 0.5 s on onPC 2.5.1.1.
- To send a track again, empty the track (`DELETE /timecodes/<no>/tracks/<key>/events`) and send its events again. The cues are changed or added one by one, as somebody may have programmed them.
- An executor's key, and each way its encoder turns, can run a command of its own: `KeyUseCustomCommand` `Yes`, `KeyAddExecutor` `No` and `KeyCommand`, and the same with `EncoderLeft` and `EncoderRight`. With `SendOSC`, a turn sends a message for each click. A key set to `Go+` on a macro answers OK when it's pressed through MAson, and runs nothing.
- `Assign Sequence 5 At Page 2.201` can answer OK and leave the executor empty, mostly with a lot of them in a row. Asking again a little later works, so what's there is read back (`GrandMA3Page.swift`). It also replaces what's on an executor without asking, and the executor keeps what its key and fader did for the last one.
- To empty an executor, run `Delete Page 2.101 /NoConfirm`. `DELETE /show/DataPools/1/Pages/2/101` goes by its place among the page's children, and moves those after it down by one: what was on 215 was on 214.
- With `Send` on in an OSC line, a fader that moves sends `/14.14.1.6.<sequence>` with `FaderMaster`, `1` and the level from 0 to 100. That's all sequences' faders, and the number is the sequence's, not the executor's.
- A cue's out fade is the same as its in fade until somebody sets it, so changing one can change both.
- An event's `id` is its place, so deleting one moves those after it down: the last goes first.
- A timecode event's `Top` starts its sequence again at the first cue, and needs no cue given.
- Two tests that add sequences at the same time take each other's numbers: those run one at a time.
- grandMA3's timecodes read out at 24, 25, 30 or 60 fps, with no 29.97. Times are in seconds, so events still land right.
- Double quotes are dropped from names, so ours are sent as single ones.
- Which routes have been tried on which grandMA3 is in MAson's `docs/compatibility.md`.

## Apple's transcription (macOS 26's `SpeechTranscriber`)

- It gives times for each word, end to end: a word before a pause is stretched over it, and one after can start in the silence. `Lyrics.settle` puts them right from the sound.
- It needs no permission from the user, but each language is fetched once. `assetInstallationRequest` still gives a request when the language is there already, so ask `AssetInventory.status` first or it won't work offline.
- An instrument or a chopped-up vocal comes out as one letter over and over.

## Whisper (whisper.cpp 1.9.6)

- Its usual settings do best. `-mc 0 -sns`, often suggested to stop it repeating itself, lost the last 40 seconds of a track.
- Given a whole track, it takes a phrase that's repeated for one it has written, then skips ahead or writes a pile of words at one moment. On a clear vocal with a looped hook that lost a third of the singing, and on another more than 80%. In pieces of about 8 seconds, cut at the silences, 85 to 87% of the same two was covered, for 1.4 to 4 times the time. On three more, 37% became 80%, 71% became 93%, and 94% stayed at 93%. A whole mix went from 47 to 73%. Pieces of 20 seconds were no better than the whole, and 4 took twice as long as 8.
- With `-dtw`, its word times come about 0.17 s after the voice on split vocals, so that's taken off.
- A letter that isn't in English can be split across two tokens, so what it writes isn't always proper UTF-8 and has to be mended before it's read as JSON.
- Turbo took 4 to 9 seconds for a minute of track, where Apple's took 1.4.

## The screen off or locked

- `NSAnimationContext` animations don't move on, so an animated scroll stays where it was. Go straight there when the window's `occlusionState` hasn't got `.visible`, which also covers a test's window that's never shown.

## Mouse events in tests

- Events made up and given to `NSWindow.sendEvent` never reach SwiftUI's gestures in a window that isn't on the screen, nor start a drag in a list or table. A test that does that passes or fails whatever the code does: call what the gesture calls instead. An AppKit view's own mouse methods can be called.

## The network

- Two sockets sharing a port (`SO_REUSEPORT`) both get what's broadcast or multicast, but only one of them gets what's sent to this Mac alone. So all of Markery's Art-Net comes through one, `ArtNetPort`.

## Core MIDI

- What's plugged in later is only noticed, or even listed by `MIDIGetNumberOfSources`, if the app's first MIDI client was made on a thread that's running its run loop. Made on any other thread, nothing ever changes. `MIDISetup.start` makes the first one on the main thread, before anything else. So a test that keeps the main thread busy fails the MIDI ones beside it, on a slow computer: on GitHub all the tests are one process.

## The thread checker

- It can't see Swift counting who shares an array. A struct with an array in it, copied out of a `Mutex` and read outside, is reported as a race once the owner changes its own in place. Work out what's wanted inside the lock instead of handing a copy out.
- Nor can it see Core MIDI's thread being handed something new. Taking and letting go of its lock once as it's made shows it.

## GitHub's compiler

- It's an older Swift than this Mac's Xcode, and refuses a local named after a function that's called where it's worked out (`let words = … words(of:)`). The command line tools' Swift here is the same version (6.3.3), so it can stand in: a crash there is a crash on GitHub. It has no SwiftUI macros, so write `@Entry` out by hand first, in a worktree, then run `DEVELOPER_DIR=/Library/Developer/CommandLineTools scripts/swift build -c release -Xswiftc -external-plugin-path -Xswiftc "$P/lib/swift/host/plugins#$P/bin/swift-plugin-server"`, with `P` Xcode's `Platforms/MacOSX.platform/Developer/usr`.
- It's slower than this Mac's, and gives up on long expressions that are fine here, one file at a time. To find them all at once, build into a folder of its own with `-Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=100`, and split up what's slowest.

## NDI

- Its library is loaded with `dlopen` from `/usr/local/lib/libndi.dylib`, where NDI's own installers put it. There's no other standard place on a Mac.
- Sending a 1080p picture takes about 10 ms of a core, so it has a queue of its own. Two at 30 a second took a bit over half a core on an M1 Max, and next to nothing with nobody watching.
- `NDIlib_find_wait_for_sources` comes back as soon as anything changes, not when the source you want is there. Go round again.

## Premiere and After Effects

Found in 2027 (27.0.1).

- After Effects runs a script sent by AppleScript: `osascript -e 'tell application "<path to the app>" to DoScriptFile "<file.jsx>"'`. It only hands back numbers, so have the script write what it found to a file.
- Premiere has no such command, but takes scripts from After Effects through `BridgeTalk`, with `premierepro` as the target. `send(seconds)` waits for the answer.
- Premiere imports the XML without its audio, and says nothing, if a track has `totalExplodedTrackCount` without `currentExplodedTrackIndex` spelt just so. The files are in the bin, but the track is empty. To see how it writes something itself, use `sequence.exportAsFinalCutProXML(path, 1)`.
- Premiere keeps one marker in each frame, and drops the rest as it imports.
- Premiere's scripts give a clip's volume as 0.178 for 0 dB, as the most is 15 dB.
- A new comp in After Effects at 29.97 doesn't count in drop frame until `comp.dropFrame` is set. `timeToCurrentFormat` ignores that setting; `displayStartFrame` shows what's right.
- After Effects rounds a comp's length down to a whole frame.
- Premiere's import takes colours and opacity keyframes for a still, and neither for a colour matte (`generatoritem`). Clips with the same file share one item, and its markers, unless each has its own `masterclipid` and file id. Keyframes come in linear, however they're written.
- A new text layer in After Effects has the look that was used last, so a script sets its size and colour. `keyValue` gives a text key with its look, so changing `text` and setting it again keeps how somebody styled it.
- Premiere imports an `.srt` with `importFiles`, as captions. Its sequence XML has no way to hold any.
- After Effects keeps what `MarkerValue.setParameters` is given, and a layer's or comp's `comment`, so a script can tell what it made before.
- `setTemporalEaseAtKey` turns a key to Bézier, so set how it interpolates after that.

## Sparkle and the Keychain

- SwiftPM looks in the Keychain for a GitHub password before it downloads a binary package, and waits for whoever's there to answer: with nobody there it never ends. `scripts/swift` turns that off.
- A Keychain item can be read without asking only by the program that made it: `generate_keys` made Sparkle's key, so `generate_appcast` waits for an answer too. `scripts/appcast` gets the key from the first and gives it to the second.
- An app with no Developer ID (signed `-`) can be updated: the EdDSA signature is enough, and the new one only has to be signed validly in its own right.
- `generate_appcast` names the feed after the end of `SUFeedURL`, so ours came out as `version` until it was given a name.

## Asking other apps to do things

- Until somebody answers macOS's question about controlling an app, whatever is sent to it waits, and then fails as timed out (-1712), not as refused (-1743). So Markery asks when the setting is turned on, off the main thread and with no limit, and not as a track starts.
- `AEDebugSends=1` prints what's sent, from `osascript` or from us, so the two can be compared with no app answering.
