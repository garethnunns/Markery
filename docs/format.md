# The project format

**It can change until 1.0.0, and Markery only opens the format it saves.** It's written down so that other programs, and Markery on the web and Windows, can open the same projects.

A project is a folder ending in `.markery`, which the Mac shows as one file:

```
Show.markery/
  project.json                  {"format": 3, "id": "<uuid>"}
  history/<writer>/0001.jsonl   the edits
  media/<kind>/<track>/<file>   audio and video copied into the project
  waveforms/<sample>.peaks      what to draw for each file, linked ones too
```

It's made to sit in a folder that Dropbox, Google Drive or a NAS shared between users, who may be editing at the same time or offline.

- **A file has one writer.** A computer only adds to its own folder in `history`, so two never change the same file.
- **History is only added to.** Undoing adds an edit that puts the old values back.
- **Media never changes.** The same file is stored once. Media can also be [linked](#media) where it is.

## Edits

A line in the history is one edit, and one undo step. It takes effect whole or not at all:

```json
{"n": 41, "at": [1798574400000, 0], "by": "<person>", "label": "Move 2 markers", "set": [
  {"id": "<uuid>", "time": 7056000000},
  {"id": "<uuid>", "time": 7408800000}
]}
```

| Field | |
| --- | --- |
| `n` | Counts up by one in each writer's history, so a gap shows that something hasn't synced yet. |
| `at` | When: milliseconds since 1970, then a counter for edits in the same millisecond. It's never earlier than an edit the writer has already seen, even if the computer's clock is wrong. |
| `by` | The person who made it. |
| `label` | What the history and the Undo menu call it. |
| `undoes` | The edit this one undoes, if it does: `{"writer": "<writer>", "n": 40}`. |
| `set` | The things it changes, each with only the fields that change. |

There's no separate way to add or remove. Setting fields on a new `id`, with its `kind`, adds it, and `"removed": true` removes it, so it can be put back. `null` clears a field.

**Putting them together.** Edits are applied in order of `at`, then by the writer's name. The last to set a field wins, field by field: if one person renames a marker while another moves it, both happen. The order files arrive in makes no difference.

**The writer** is a new random name whenever the app can't tell that the end of a history is its own, such as after a backup is restored or a project is copied. A new file starts at about 1 MB, as sync services often send a whole file again when it grows.

## What's in a project

Lengths and moments are whole numbers of ticks, 705,600,000 a second, from the start of the track. Colours are `#RRGGBB`. `order` is text that sorts by its bytes, from `0` to `9` then `a` to `z` and never ending in `0`, so something can be put between two others without changing either.

| Kind | Fields |
| --- | --- |
| `project` | `name`, `frameRate` (`24`, `25`, `29.97df` or `30`, as text; 25 if left out), `sends`: what the sections send. Its `id` is the one in `project.json`. |
| `person` | `name` |
| `list` | `name`, `order` |
| `item` | `list`, `track`, `order`: a track's place in a list. A track can be in several. |
| `track` | `name`, `artist`, `startTimecode` (`01:00:00:00`, or midnight if left out; if the frame rate has changed and it has no such frame, the first of that second), `key` (`C`, or `F#m` for F sharp minor), `version` (the one in use), `ordersDrums`: the drums are in the order of their stems, rather than in Markery's order for a kit, `show`: it's [a recording of a whole show](#shows). In grandMA3, `grandMA3Name` is what it's called, `grandMA3Short` what its lanes' sequences start with (empty for nothing; if either is left out, it goes by its `name`), `grandMA3Sequence` the number of the first of them, `grandMA3Page` the number of the page they go on (if it's left out, the one called what the track is), `grandMA3Executors` a list of where on it, each an executor and what goes there (`101 <lane>`, `201 sections` or `202 lyrics`, and 0 for nowhere), and `grandMA3Synced` what was the same in both when they were last synced: JSON as text, only for Markery to compare with. `reaperSynced` is the same for Reaper |
| `version` | `track`, `name`, `order` |
| `stem` | `track`, `name`, `stemType`, `order`, `gain` (1 is as recorded, 0.5 is half), `muted`, `solo`, `output` (the first of the pair it plays on, counted from 1, as text; left out, it goes wherever that Mac sends its `stemType`, which is with Main unless it's been changed), `colour` (only used without a `stemType`, whose colour it has otherwise), `side` (`left` or `right`, for a file that's one side of a pair; both if left out) |
| `clip` | `stem`, `version`, `media`, `time`, `trim`: what a stem plays in one version of the track. `time` is where in the track it starts, `mediaStart` where in the file, and `length` how much it plays, or the rest of it if that's left out. `fileChannels` is a list of which of the file's channels it plays, counted from 1: one, or a left and a right. It's the first two if left out. With `mono`, the two are mixed and played the same on both sides. `trim` is how much louder the file is made, before the stem's `gain`: 2 is twice, and it's 1 if left out. A stem with a clip in another version and none in this one isn't part of it. |
| `media` | `name` (as imported), `extension`, `size` in bytes, `sample`, `sha256` and `file` if copied, `path` if linked, `length`, `sampleRate`, `channels` |
| `stemType` | `name`, `icon` (an SF Symbol, or `snare`, which Markery draws), `colour`, `order`. The ones Markery starts with have the same `id` in all projects (`kick`, `backing-vocals`), so two people adding Kick add the same one. They're added when first used. A stem that's all of the music is `main`. One with no type is a part that Markery has no name for. |
| `lane` | `name`, `colour`, `stemType`, `order`, `sends`, `holds`, and its [fades](#fades): shared by the whole project, so Kick is the same lane in each track. One with a `stemType` is shown with the stem of that type and in its colour, a little lighter or darker for each after the first, whatever its own `colour` says. `below` puts it somewhere other than with its stem: under the first stem of the type with that `id`, under the stem with a name (`stem:Riser`, in capitals or not), or at the top (`top`). In a track with no stem of that name it's with its `stemType`, if it has one. |
| `marker` | `track`, `lane`, `time`, `length`, `name`, `number`, `note`, `colour`, `sends` and [fades](#fades) (the lane's, if left out) |
| `point` | `track`, `lane`, `time`, `value`, `handleIn`, `handleOut`: see [curves](#curves) |
| `pattern` | `track`, `lane`, `time`, `length`, `end`, `pattern`: see [patterns](#patterns) |
| `section` | `track`, `time`, `number`, `name`, `colour`: lasts until the next. `number` is its cue number. One with none has the next whole number after the one before, or one between if that's taken (3.5). `sends` is the project's, if left out. `fadeIn` is how long it takes to come in. In a show, `plays` is the track it is and `version` the one of that track's versions that plays this part of the recording. |
| `tempo` | `track`, `time`, `bpm`, `ramp`, `beats`, `unit`: see [the beat grid](#the-beat-grid) |
| `lyric` | `track`, `time`, `length`, `text`, `words`: a line of the lyrics. `words` is a list of when each word starts, counted from `time`, with one for each word of `text` split at spaces. If it's left out, or there are more or fewer, it isn't known. |
| `note` | `track`, `time` (left out for the whole track), `text`, `done` |

### Where things came from

A `list`, `track`, `lane`, `marker`, `section` or `lyric` can have a `source`, which says what it is in the program it was imported from: `cuepilot:` and its id there. Importing it again changes what has the same `source`, and removes what's no longer there. What has none is left alone.

### Shows

A track with `show` is a recording of a whole show. Its sections can say which tracks they are, with `plays` and `version`. That version's clips play the same media as the show's, from further into it, and can go on past the end of the section. Nothing is cut: how far apart the two are is worked out from where each plays the same file.

### Fades

`fadeIn` and `fadeOut` are how long a fade takes, on a lane or a marker: a number of beats, such as `{"beats": 0.5}`, or a length of time. Beats go by the tempo where the marker is, so the same lane fades faster in a faster track, and at 120 beats a minute in a track with no tempo. What a marker has comes up from its `time` over `fadeIn`, stays up until its `length` has passed since it started, and goes down over `fadeOut`. If the next marker in the lane comes first, that one carries on from how far up it was. Each fade is eased at both ends, `3x² - 2x³`, unless `linear` is true. A marker's own `false` is for one that's eased in a lane that's linear, and its own 0 for one with no fade in a lane that has one.

### Patterns

A lane whose `holds` is `hits` is a cue stack: its markers are hits that go on and off. One with no `length` lasts half a beat, counted as fades are. A hit's fades are inside its `length`: it starts to go `fadeOut` before the end, and has gone by then. If there isn't room for both, it comes up first.

A `pattern` is a stretch of a lane that repeats. The markers from its `time` for its `length` are the first time round. They come round again, one `length` after another, until `end`, which can be part way through. The repeats aren't in the project: they're worked out from the markers. A marker at the very end of the first time round isn't in it.

- **They're counted in quarter notes** along the beat grid, not in time, so repeats after a change of tempo are still on the beat. A hit's length goes the same way. With no grid it's 120 beats a minute, which comes to the same as counting in time.
- **One with a `pattern`** plays the markers of the pattern with that `id` again, from its own `time` to its `end`, such as after a break. It has no `length`, and is in the same lane. If the other isn't there it plays nothing.
- A hit that would go on past `end` stops there.

### Curves

A lane whose `holds` is `curve` has `point`s instead of markers. They're places a line goes through, all through the track, to say how far up something is: a fader, or the size of a picture. `value` is from 0 to 1. Before the first it's as it is there, and after the last the same.

`handleIn` and `handleOut` make the line a cubic Bézier. Each is an object with a `time` and a `value`, both counted from its point: `{"time": 352800000, "value": 0.5}` is half a second later and half of the way up. A `handleIn`'s time is below 0. With no handles at either end, the line between two points is straight. A handle that reaches past the next point is shortened along its own line until it doesn't, so the line never goes back in time, and what's above 1 or below 0 is brought back to it.

### The beat grid

A track's `tempo`s, in order of `time`, make its grid. The first is the start of bar 1, and before it the beats carry on backwards at the same speed.

- **`bpm`** is quarter notes a minute whatever the time signature, from 10 to 999. In 6/8 at 120, there are 240 beats a minute.
- **`ramp`** moves the tempo in a straight line over time to the next one's `bpm`, arriving at its `time`. Without it, the tempo changes there.
- **`beats` and `unit`** are a time signature, 6 and 8 for 6/8. One that has them starts a new bar, even part way through the last. One without them only changes the tempo: the beats are counted on through it. The first is in 4/4 if it has none.
- One with no `time`, or a `bpm` out of range, is left out.

Markers, sections and notes have times of their own, and nothing in them says they're on a beat. The app moves them if it's asked to when the grid changes.

### What's sent

`sends` is the MIDI or OSC message that goes out as the playhead reaches a marker or section. It's text, in words with spaces between them:

| Message | |
| --- | --- |
| `note 1 60 127` | A MIDI note: channel (1 to 16), note and velocity. It's held for the marker's `length`, or a tenth of a second. |
| `control 1 7 127` | A MIDI control change: channel, controller and value |
| `program 1 5` | A MIDI program change: channel and program |
| `osc /cue/5/start 0.5 "two words"` | An OSC message: its address, then any arguments. A whole number is an int32, one with a decimal point a float32, `true` and `false` themselves, and anything else a string. In quotes it's always a string, with `\"` for a quote and `\\` for a backslash. |

- MIDI's numbers other than the channel are 0 to 127, as they're sent. Some programs count them from 1.
- **`{number}`** is the marker or section's cue number, and **`{name}`** its name. In an OSC address, what an address can't have in it becomes `_`. One that needs a cue number, or needs it to be one MIDI can send, isn't sent without it.
- **`{value}`** is how far up a curve is, and is only for a curve's lane: 0 to 100 as a float32 in OSC (`osc /fader/1 {value}`), and 0 to 127 in a MIDI control change (`control 1 7 {value}`). It's sent as the line changes, up to 40 times a second, and 4 times a second while it doesn't. A curve's lane sends nothing without it, or with a `{number}`.
- One that can't be read is kept, and not sent.
- Where they go isn't in the project. It belongs to the computer that's sending, which sends nothing until it's told to, so opening somebody's project can't set anything off.

## Media

A file is copied into `media`, or linked where it is with a `path`. A project can have some of each, and one that's linked can be copied in later. Markery copies audio and links video unless it's told otherwise.

- **`path`** is from the folder the project is in (`../Stems/Kick.wav`), so both can be moved together. A file on another drive has its whole path, which only finds it on a computer where the drive has the same name.
- **`file`** is where a copy is, in `media`: `Audio/Paper Lanterns/Paper Lanterns - Kick 1eca9f23.wav`. It's named so that somebody watching it sync can tell what it is, and `file` is the only thing that says where it is.
  - The first folder is `Audio`, `Video`, or `Show Records` for what was added to one. The next is the track it was first copied for.
  - The name is the track's, unless the file's has it in already, then the file's own and the first eight characters of its `sha256`, so two that are called the same never meet, even if they're added on different computers.
  - What a file can't be called on a Mac or Windows is a `-`, and a track or a file with a long name is cut to 120 bytes.
  - It stays where it is if the track is renamed or it's used in another, so nothing is uploaded again.
- **A copy is used before a link**, if there are both.
- **`sample`** is the SHA-256 of three pieces of 1,048,576 bytes: from the start, from half the size (rounded down), and the end. For a file no longer than the three, it's the SHA-256 of all of it. With `size` it tells whether a linked file has changed, and finds one that has moved, without reading a recording of a whole show from end to end.
- **One recording can be in many tracks**: each has a clip that plays its own part of it.

### Waveforms

A file's waveform is kept in `waveforms`, named after its media's `sample` (and the channels, if a clip chooses them: `<sample>-3.peaks`), so that it's only worked out once and still shows for somebody who hasn't got the file. One that's missing or can't be read is made again. Numbers are little-endian:

| Bytes | |
| --- | --- |
| 8 | `MKPEAKS2` |
| 8 | The file's length in seconds, as a double |
| 8 | How many of the next there are in a second, as a double: a 64th of the sample rate |
| 1 | 1 if its two sides are the same, and 0 if not |
| 1 each | The loudest sample on either side in each 64, 255 being full scale |
| 1 each, three times | The same in each 256, of the two sides mixed: the lows (below 200 Hz), then the middles, then the highs (above 2,500 Hz) |

## Syncing with a server

Nothing here is a server, but the history is made so that one can hold it as another computer does. As a writer's edits are counted, two copies are brought together by each sending the edits the other lacks. Edits made on a website have a writer of their own. A copied file is sent once, by its `sha256`; a linked one has to be sent too before it can be played anywhere else.

`by` says who made an edit, but doesn't prove it: a server checks who's sending.

## Opening one safely

- A last line that's cut short is left alone until the rest arrives.
- A gap in `n`, or media that isn't there, is shown as missing. Nothing is removed because of it.
- Two copies of a file made by a sync service ("conflicted copy") are both read: the same writer and `n` is the same edit.
- Kinds and fields this version doesn't know are kept, and written back as they were.
- A higher `format` than the app knows opens to look at, not to change. A lower one doesn't open.
