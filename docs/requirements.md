# Requirements

All that Markery is meant to do, and what has been decided about how. [The roadmap](roadmap.md) has the order it's being built in, and a version here is the one it's planned for. "Later" has no version yet.

## What it's for

- A tool for live professionals to mark up music for shows. It has to be clean and easy to use, with Logic as the reference.
- Open source. People keep their projects where they like: their Mac, Dropbox, Google Drive or a NAS.
- The Mac app first, then the web, then Windows, which can be a separate app that feels different.
- The only thing to be paid for is the hosted web version, by usage. Its server's code is in the repository too, so it can be self-hosted.

## Tracks and stems

| What | Status |
| --- | --- |
| Files copied into a project can be told apart as they sync: folders for audio, video and show records, then the track, with its name on the file too | Done |
| Project, then lists, then tracks, then markers and cues. A track is one piece of music and its whole timeline, and the files in it are its stems: the main mix, the instruments or a video. | Done |
| Adding an empty track, to mark up before there's any audio | Done |
| More lists: set lists, or A, B and C lists for DJ shows. A track can be in several. | Done |
| Import audio, and which stem each file is worked out from its name. One file with all of the music is **Main**. | Done |
| The timecode a track starts at, found in the files as they're imported, or typed | Done: from LTC, a video's timecode or a broadcast WAV |
| Stem types with icons: Drums, Kick, Snare, Clap, Toms, Hihat, Crash, Percussion, Bass, Guitar, Keys, Synth, Vocals, Backing Vocals, Timecode | Done |
| A project's own stem types, added to that list | Done |
| Drums grouped together, and the timecode in a row of its own at the top | Done. The group has mute and solo, with no level of its own. |
| Video, linked where it is unless it's copied in, and whole show records | Video is done: it plays in step with the track in a panel, which can have its own window. So are whole show records: the recording stays whole, with its tracks marked along it, and each track has its part as a version that carries on into the next. The tracks are found by timecode or from sections, and a camera is lined up with a desk's recording by timecode or by sound. |
| Smaller copies of big videos, to watch in the app and hand over: 1080p or 720p, as they're imported or from the media manager | Done, in HEVC, in the background. Audio isn't made smaller. |
| Several videos at once, side by side and in sync with one another: a show record, the content, a previs and a rehearsal, say | Done, in the video panel |
| Split stems: individual drums, vocals, bass, guitar, keys and synths. It's on the Mac, included in the app, with no account. Those the track hasn't got are left out. Other is what's left without the ones that are chosen, so they add up to the song. With an instrumental beside the whole mix, the vocal is one less the other. | Done, with MVSEP's 53-stem model through [markery-stems](https://github.com/garethnunns/markery-stems) |
| Files with the track on one side and timecode on the other: found as they're imported and split, so the code is never heard. Which channels a stem plays can be chosen too, and a file's channels split by hand. | Done |
| Meters on the stems, in their faders, stereo for a stereo file and grey for a muted one | Done |
| Lyrics, transcribed on the Mac from the vocals or whichever stems are chosen, or pasted in and only timed | Done, with Apple's transcription on macOS 26 or later, or Whisper as a download. They go to After Effects as a text layer, to Premiere as captions, to Reaper as a track of text items, to grandMA3 as a sequence with a cue for each line, and to CSV as rows. The last three can be read back. |
| Tick boxes when importing a track, to split it into stems and transcribe it | Done, one track after another |
| A trim for each file, to match the loudness of tracks and stems, and normalising to 0 dB by setting it, for one stem or a whole track as it's imported | Done |
| Versions of a track's audio, compared when a new one arrives | Done: heard from the same place without stopping, with which stems have changed and where, and the markers moved to match. It goes by loudness, so it doesn't notice a change of sound at the same level. |

## The timeline

| What | Status |
| --- | --- |
| Markers in lanes with colours. A lane linked to a stem sits under its waveform, and a stem can have several: a snare, and the fast one in a build. | Done |
| Lanes with nothing in for a track are hidden, as not all tracks have everything. They can be shown one at a time, or all of them. | Done |
| Lane templates: the usual lanes, with their colours, fades and stems, saved to start a new project with or add to one | Done, for this Mac. Their MIDI and OSC cues go with them. |
| A marker with no name is listed under its lane's, in grey | Done |
| Sections (Intro, Verse), numbered as the track's master cue list, to match the master stack in grandMA3 and the sections in Disguise | Done, and sent to grandMA3 as a sequence. Disguise is with the live links. |
| Find the sections from the audio: where they start, and which are verses and choruses | Done, from the stems, the beat grid and the lyrics if they're there. Tried on two songs: check them by ear. |
| Subsections (1.1) | Later. A section can have a number like 1.1 already. |
| Cue stacks and patterns: a lane is either markers or a cue stack, whose hits go on and off. Mark a kick or a synth line once, and repeat it along the grid as far as it goes, with breaks | Done. Changing the first time round changes them all. The hits and their releases are numbered 1, 2, 3, and grandMA3 gets the same cues, which needs MAson 0.9.0 or later. |
| Fades in and out for markers, for a lane or one marker, in beats so that they go with the tempo, or in seconds: a snare's flash and how long it takes to go. Each is eased in and out unless it's set to linear. They're drawn on the timeline, where a marker's can be dragged. | Done, in all the exports but Reaper's, which has nowhere for them: keyframes in After Effects and Premiere, columns in a table, and the cue's times in grandMA3, so the executor has them. grandMA3 isn't told the curve. |
| Those fades worked out from the sound when markers are made from transients: how fast each hit comes up, holds and dies away, the same for the lane or one for each | Done |
| Curves: a lane that's a line with handles to bend, for a lighting fader or the size of something in After Effects | Done. After Effects has the same curve, and Premiere and Reaper straight lines close to it. It's sent live by OSC and MIDI. In a grandMA3 timecode it moves a Temp fader. |
| A curve that follows a voice or a synth, by its volume, its pitch or some of each, with sliders to dial it in | Done |
| A fade for each section, for grandMA3's main stack and Disguise | Done for grandMA3. Disguise is with the live links. |
| Notes, for a moment or the whole track | Done |
| A list of all the markers and sections, to search, sort, go to and change, as in Reaper's marker manager. It follows the playhead. | Done |
| Follow the playhead, or leave the timeline where it is | Done |
| See how far in it's zoomed, with a slider to change it | Done |
| Go to the start of the track or the section | Done |
| Snapping turned on and off with one switch (⌥S), and to the beats, markers and sections separately | Done |
| Loop all or part of a track, snapping to markers and sections. Turned off, it stays in grey to turn on again. | Done, and to beats |
| Waveforms kept in the project, coloured by stem, or by frequency as on a DJ player | Done |
| Two fingers to scroll and zoom, with some give at the ends | Done |
| The beat grid is the cornerstone: BPM, time signatures and tap tempo. The tempo and time signature can change any number of times within a track, at once or as a ramp. Everything can snap to it, and it's exported. When it changes, offer to move the markers on it too. | Done, but for exporting it |
| Find the BPM and key, on the Mac | Done, with where the bars start, and tempos that change or ramp. One still changing as the track starts or ends is found as steps. It's shown on the timeline to change before it's used. |
| Find transients, and make markers of them | Done, from one stem or all the drums |
| Find hits that splitting a song left out of a drum's stem, by what sounds like the ones it has | Done for kicks, snares and claps, as markers. Their sound can be moved back too, from the other stems of the same split. |
| Split those by pace, as a choice when they're found: hits that mostly fall every two beats and then move to every beat go in a lane for each | Done. It goes by the beat grid, or the usual gap if there's none. |
| Quantise the chosen markers: move them to the nearest beat or half beat | Done: to the grid lines that are drawn (Q), beats (⇧Q) or half beats (⌥Q). One undo puts them back, so there's no preview. |
| A height for all the stems, beside the zoom, that catches on the usual one: short enough to see a lot of them at once, or tall enough to see detail | Done |
| A tap from the trackpad as the playhead is dragged over the start of a section | Done |
| Main stays at the top, with its lanes, as the other stems scroll | Done |
| Drag stems and lanes up and down to put them in order, with a line where they'll land. A lane that isn't linked to a stem can go anywhere, not only at the top. How they're ordered to begin with stays the default. | Done. A lane can go with any of the track's stems, by type or by name. |
| Drag tracks to put a list in order, with a line where they'll land | Done, but not tried by hand since something that got in its way was taken out |
| See which hit each marker is on when its lane is a long way below the waveform | Done: a faint line up to it, unless they're too close together |
| A marker's name and row flash a little as the playhead passes | Done, in the timeline, beside its lane and in the marker list |
| MIDI and OSC cues | Done: notes, control changes, program changes and OSC, for a lane, the sections or one marker. All of them go to the same addresses. MIDI Show Control could be added if it's wanted. |

## Sound and timecode

| What | Status |
| --- | --- |
| Level, mute, solo and outputs for each stem. Option-click solos only that one, and again goes back. | Done |
| Collapse a stem to one line, with a thin waveform and its lanes made smaller. Soloing it opens it out until it's unsoloed, which can be turned off. | Done |
| Duplicate a stem, with its level, outputs and place, playing the same file | Done |
| Choose one or more stems, and an inspector with their name, type, colour, level, output and file | Done |
| Choose where Main plays, with one level and mute for it that's always in view | Done, in the toolbar, and by MIDI, OSC, HTTP and MCP |
| Send types of stem elsewhere, above all timecode, without setting up each track | Done, for this Mac: Timecode, Click and the rest each go with Main or to outputs of their own |
| A metronome from the beat grid, with a count-in, on outputs of its own | Done, for this Mac: with Main unless it's sent elsewhere |
| Use several audio interfaces at once | Done, by joining them into one. Only tried with virtual ones and the Mac's speakers |
| Set Main's level by sACN or Art-Net | Not done on purpose: a channel nobody has patched is at zero, which would silence it |
| A router, perhaps of nodes, with EQ and delay for each output | Done, as a panel rather than nodes: a pair can also play what another does, with its own level, delay and four-point EQ to drag about |
| Find LTC in a file, and show its offset, again after a break or a jump | Done, for stems of the Timecode type |
| Send LTC on any output, MTC, and Art-Net over the network for other computers to follow, with a start time for each track. 24, 25, 29.97 drop and 30. | Done, but not tried with a console |
| Follow LTC, MTC and Art-Net | Done, but not tried with a console. It finds the track by its start time and plays along, and at another speed the playhead goes along without sound. |

## The app

| What | Status |
| --- | --- |
| Panels to arrange as wanted, with layouts to save and recall | Done: the panels go to the left, right or bottom, or to windows of their own |
| More than one screen | Done: a panel can have a window of its own on any screen, and layouts keep where it is. Not tried by hand on a second screen. |
| A show view: a panel with the track, the section, the next cue and a countdown to it: a clear view of now and next. It goes in a layout like any other, on a second screen, and over NDI once that's done. | Done. It leaves out cue stacks and drums unless they're chosen. |
| A waterfall view: what's coming moves towards a line that marks now | Done, with a column for each lane |
| Show mode: a lock to avoid changes during a show, while it still plays, moves around and sends timecode and cues | Done, for this Mac: others with the project open can still change it |
| A media manager, opened from the File menu, listing all of the project's media, where each file is, and which are missing or still online. Linked files can be collected into the project from it, one or all, to hand it over. | Done, and files that have moved can be found again, if they're the same ones. Files that aren't used any more are listed, and can't be removed, as the history has them. |
| NDI output, for other computers and screens on the network to show, with what's on it arranged and saved as the window's layouts are | The show view and the waterfall are done, one source each. Choosing and arranging what's on a source is wanted, with no version yet. NDI's library isn't open source, so it's never linked to or shipped: Markery loads the copy that NDI's own tools install, as NDI's documentation suggests for open source. |
| Control it by REST, from the same Mac or other computers | Done: [remote control](api.md). Other computers are let in separately, and a password is optional: with one, playback can stay open while changes need it. |
| Control it by MIDI and OSC | Done: playing, moving around and adding markers. MIDI buttons are learnt, and OSC has set addresses. Off until it's turned on, and OSC from the network is a choice of its own, as it has no password. |
| Macros in grandMA3 that control Markery by OSC, starting at a number you choose, and the line they need in its OSC settings if you want it | Done, with MAson 0.8.0 or later. A macro of somebody else's is never replaced. |
| A page for each track in grandMA3, with its name, and a panel that shows what goes on which executor: dragged about, or given out from 101, with the sections on 201, lyrics on 202 and curves from 301 | Done, and synced both ways. What's on a page that isn't the track's is never replaced. Where the macros go is up to whoever's at the console. |
| What's new is shown the first time a newer version is opened | Done, with its headings to jump to |
| What's New as a tour of the main changes: a list of them down one side, and for the one that's chosen a short animation, a few words, **Learn More** to its place in the help, and **Next**. The rest of the release notes are a click away. The animations are drawings of the app rather than recordings, each made once and played on the website too. They stay still for somebody who has Reduce Motion on. | To do |
| What each track is called in grandMA3: a name, a short one that goes before its lanes (`HO_Kick`), its first sequence and its page. Markery guesses the names, and says if two tracks have the same one. | Done |
| Sync a track with grandMA3 both ways: what's new, changed and deleted is listed by which of them changed it since the last time, and each can be sent, brought back or left | Done. Cues are never deleted from a sequence, as there may be looks in them. |
| Control it by sACN and Art-Net | Done, but not tried with a console: each thing it can do has a channel, in a fixed order from the first one you choose. It doesn't answer Art-Net's own search for devices, so a console sends to all, or to this Mac's address. |
| An MCP server, so AI assistants can read and mark up a project, with the same commands as REST | Done |
| All changes kept, with who made them and when, media included | Done. They can be looked through, with the project shown as it was, and gone back to: all of it, one track, or one change. |
| Light, dark, or as the Mac is | Done |
| Tooltips throughout | Done |
| Thorough help | Done: [the help](help.md) is in the app too. Video by 1.0. |

## To and from other programs

"Live" is a link while both are open, rather than a file.

Imports start from one window too: where from, then what's there. Everything that's exported as a file goes from one window: where to, which tracks, and what of them. Syncs with an open project or a console have their own, as they compare both sides first.

| Program | In | Out | Live | Status |
| --- | --- | --- | --- | --- |
| Reaper | ✓ | ✓ | ✓ | `.RPP` both ways (tracks, tempo, markers and regions), importing an open project, and syncing markers and sections both ways with an open project, are done. Syncing needs Reaper 7.72 or later, on the same Mac. |
| grandMA3 | ✓ | ✓ | ✓ | Syncing tracks both ways through [MAson](https://github.com/garethnunns/MAson) and reading its timecodes as new tracks are done. The live link is 0.5. |
| Another Markery project | ✓ | | | Done: whole tracks, or their markers, sections, beat grid, lyrics or notes into a track that's there, or only lanes |
| A cue sheet, printed or as a PDF | | ✓ | | Done: a track's sections, cues, timecodes and notes, or a whole list's, for departments not running Markery |
| CSV and TSV | ✓ | ✓ | | Done, laid out as Reaper's |
| Premiere, After Effects | | ✓ | | Done, and tried in Premiere and After Effects 2027 with made-up tracks. A lane is a null in After Effects, with a slider for expressions to follow, and a clear clip on its own video track in Premiere. Run again, After Effects' script changes what's there. The tests run After Effects' script against a stand-in, so a change to either is tried in the real one too. |
| Any DAW, as stems | ✓ | ✓ | | Done: a WAV for each, all starting where the track does |
| Disguise, Pixera | ✓ | ✓ | ✓ | 0.5 |
| CuePilot | ✓ | ✓ | | Done: all of the project that's open in it, through its CueApp server, and again to bring it up to date. Its `.cue` files both ways, of an item, a rundown or a whole project, and the CSV it exports of one mix. A file from Markery opens in CuePilot. Camera cuts will make more of it. |
| Ableton, Logic, LiveEdit | ✓ | | | 0.5 |
| CuePoints | ✓ | ✓ | | 0.5 |
| Avolites, Chamsys, QLab | | ✓ | | Later, low priority |
| Unreal | | ✓ | | Later, very low priority |

LiveEdit and CuePoints need sample files to work from: nobody has looked at their formats yet.

## Getting started

| What | Where it's got to |
| --- | --- |
| A demo project in the app that shows as much of it as can be, with music that can be given to anybody | Made, and not out yet: two songs by Josh Woodward (CC BY 3.0) and an electronic track in 7/4 by WangleLine (CC BY 4.0), each with its mix and its stems. It'll be downloaded from the **Help** menu, so that the app and its updates stay small. |
| A short walkthrough of that project | Later, once the app isn't changing so much |
| Saying when there's a new version, and installing it | Wanted next, with Sparkle. It doesn't need Apple's signing: it checks updates against a key of our own. |
| Bug reports and ideas sent from the app, without an account, as public issues on GitHub. After a crash it opens itself again and asks. Somebody who wants a reply emails, with a log the app can save. | Done |

## On the web

After 1.0, or beside it.

- Listen, watch and leave notes at a moment.
- An area for artists and MDs to send in tracks, and Ableton and Logic projects.
- One owner for each project, who can add viewers and collaborators.
- Audio, markers and cues synced between people as they work.
- A page of what has been happening in a project.

## Stretch goals

None has a version yet, but nothing built before then should rule them out.

- Pioneer DJ control, with timecode that follows the players. Its speed changes as they play, stop and go backwards, which is why timecode is a position and a speed throughout.
- Camera cutting for Blackmagic ATEM and Ross, with the cuts going to CuePilot as a mix
- Planning pyro: what fires, where and when, on the same timeline
- Recording audio, video, MIDI and OSC as they come in
- Streaming what comes in, locally or over the web, for review live or afterwards
- Making the show records: recording a camera or capture card, the desk's audio and the timecode straight into the project
- Controlling HyperDecks to record, and importing what they recorded (low priority)
- Deep control of Resolume
- Webhooks and the like, to link to Airtable and Google Sheets
- User scripting
- Watermarks on videos
- An overlay on a show record saying which track it's on and the timecode, perhaps with a logo of your own, to export as a video with its audio
- Managing share links: only some tracks or lists, with a password
- Limiting people to some tracks or lists
- Turning down other apps than Spotify and Music, such as a browser, when playback starts. Those two are done, by asking them to change their own volume. The rest would mean Markery listening to what they play, and asking to be allowed to.

## Decided

- **Swift, macOS 15 or later, Apple silicon.** SwiftUI for panels and lists, AppKit for the window and timeline, and our own Core Audio output with a small C++ engine that Windows can use too.
- **One repository** for the Mac, web and Windows. They share the file format and its fixtures.
- **AGPL-3.0.** Others' work can't be relicensed without their agreement, so if that might be wanted, a contributor agreement comes before accepting any.
- **Audio is copied** into a project and **video linked**, unless somebody chooses otherwise.
- **Lanes belong to the project**, markers to the track.
- **The latest change wins**, field by field. The earlier one stays in the history.
- **No Mac App Store**, as its terms sit badly with the AGPL: a notarised DMG from GitHub, updated with Sparkle.
- **No AI-generated music** in the demo, the pictures or anything else that's shipped, as many of the musicians this is for are against it.
- **A set list doesn't run itself.** Playback stops at the end of a track, as going straight on to the next is rarely wanted.
- **It all works offline.** Shows are often worked on without a connection, so what the app needs is in it, or can be downloaded ahead of time.
- **Lyrics** are tried on real tracks with both Apple's own transcription and Whisper (through whisper.cpp, which Windows can use too). If Apple's is good enough it's the default. Whisper isn't in the app, for its size: it's offered the first time lyrics are tried, and in the settings to download before going offline. Its licences were checked at their source: the code and the weights are both MIT. On a minute each of three tracks, Apple's got about as many of the words as Whisper's large and turbo models, took 1 to 2 seconds rather than 3 to 17, and nothing had to be downloaded with the app. Neither made sense of a vocal that had been chopped into samples. So Apple's is the default. Whisper's own program (7.5 MB) is in the app, and only its model is downloaded: large turbo, 574 MB, from Hugging Face, at a fixed version and checked against its hash.
- **Models** for splitting stems need their licences checked before they're used. MVSEP's own 53-stem model and SubRoformer are MIT, by their authors' own word, and no track is ever uploaded. How well they do guitar, keys and synths needs trying before it's promised.
