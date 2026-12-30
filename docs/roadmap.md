# Roadmap

What's being built, in order. Plans change: this is the current one. [Requirements](requirements.md) has all of it in detail, and the stretch goals.

## 0.1 - mark up and export

- [x] The repository, its checks and its rules
- [ ] Prove the risky parts: playback that never drops out, a timeline that scrolls smoothly, and a timecode show made in grandMA3
- [x] The project and its [file format](format.md)
- [ ] Songs, lists, and importing audio and stems (audio is copied into the project and video linked, unless you choose otherwise). Importing, playing and mixing work, with one list; making more lists is still to do.
- [x] The timeline: marker lanes, sections, notes and loops, a list of the markers, following the playhead, with the drums grouped and the offset of any LTC shown
- [x] The beat grid: BPM, time signatures, ramps, tapping along and snapping
- [x] Timecode out: LTC, MTC and Art-Net
- [x] Reaper, grandMA3 (through [MAson](https://github.com/garethnunns/MAson)) and CSV
- [x] Layouts to save and recall

## After that

| Version | What |
| --- | --- |
| **0.2 Show control** | Timecode in, MIDI and OSC cues, more [remote control](api.md) (HTTP and MCP from the same Mac are done), routing with EQ and delay for each output, more than one screen |
| **0.3 Analysis, on your Mac** | Lyrics. Splitting stems, transients to markers, BPM and key are done already. |
| **0.4 Video and versions** | Video, comparing versions of a song, browsing history, Premiere and After Effects |
| **0.5 Live links** | Reaper, grandMA3, Disguise and Pixera, and importing from more places |
| **1.0** | The file format settled, and full documentation |
| **On the web** | Review, notes and working together, hosted or on your own server |
| **Later** | QLab, Avolites, Chamsys, Unreal, Windows, and timecode that follows Pioneer DJ players as their speed changes |
