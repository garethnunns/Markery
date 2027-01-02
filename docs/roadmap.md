# Roadmap

What's being built, in order. Plans change: this is the current one. [Requirements](requirements.md) has all of it in detail, and the stretch goals.

## 0.1 - mark up and export

- [x] The repository, its checks and its rules
- [x] Prove the risky parts: playback that never drops out, a timeline that scrolls smoothly, and a timecode show made in grandMA3
- [x] The project and its [file format](format.md)
- [x] Tracks, lists, and importing audio and stems (audio is copied into the project and video linked, unless you choose otherwise).
- [x] The timeline: marker lanes, sections, notes and loops, a list of the markers, following the playhead, with the drums grouped and the offset of any LTC shown
- [x] The beat grid: BPM, time signatures, ramps, tapping along and snapping
- [x] Timecode out: LTC, MTC and Art-Net
- [x] Reaper, grandMA3 (through [MAson](https://github.com/garethnunns/MAson)) and CSV
- [x] Layouts to save and recall
- [x] The release, to download from GitHub

## After that

| Version | What |
| --- | --- |
| **Signing** | So that macOS opens it without asking. It needs an Apple Developer account. |
| **Updating itself** | Done, with Sparkle, from 0.3.0 |
| **A demo project** | Made, with three tracks by real musicians, to download from the Help menu. It comes after 0.3.0. |
| **Curves** | Lanes that hold a line with handles, drawn or made from a stem, sent live and exported, and Temp faders in grandMA3: done |
| **0.2 Show control** | Following timecode, MIDI and OSC cues, control by MIDI and OSC, EQ and delay for each output, more [remote control](api.md) (HTTP, MCP, sACN and Art-Net), and more than one screen: all done |
| **0.2, more of it** | A show view and a waterfall view, show mode, a media manager that collects linked files, a metronome, printed cue sheets and lane templates, and the show view and waterfall over NDI: all done |
| **0.3 Analysis, on your Mac** | Lyrics, splitting stems, transients to markers, BPM and key are done already. |
| **0.4 Video and versions** | Video, comparing versions of a track, browsing history, Premiere, After Effects, recordings of whole shows shared by their tracks, and several videos side by side: all done |
| **0.5 Live links** | Reaper, grandMA3, Disguise and Pixera, and importing from more places. Reading timecodes from grandMA3, syncing with it and with Reaper, and importing from CuePilot and exporting to it, are done. |
| **1.0** | The file format settled, and full documentation |
| **On the web** | Review, notes and working together, hosted or on your own server |
| **Later** | QLab, Avolites, Chamsys, Unreal, Windows, and timecode that follows Pioneer DJ players as their speed changes |
