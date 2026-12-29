# The project format

**A draft: nothing reads or writes it yet.** It's written down so that other programs, and markery on the web and Windows, can open the same projects.

A project is a folder ending in `.markery`, which the Mac shows as one file:

```
Show.markery/
  project.json                  {"format": 1, "id": "<uuid>"}
  history/<writer>/0001.jsonl   the edits
  media/<sha256>.<extension>    audio, as it was imported
  snapshot.json                 the project as it stands, to open quickly
```

It's made to sit in a folder that Dropbox, Google Drive or a NAS shares between people, who may be editing at the same time or offline.

- **A file has one writer.** A computer only adds to its own folder in `history`, so two never change the same file.
- **History is only added to.** Undoing adds an edit that puts the old values back.
- **Media never changes.** Its name is its contents' SHA-256, so the same file is stored once.
- **`snapshot.json` can be deleted.** It's made again from the history.

## Edits

A line in the history is one edit, and one undo step. It takes effect whole or not at all:

```json
{"n": 41, "at": [1798574400000, 0], "by": "<person>", "label": "Move 2 markers", "set": [
  {"id": "<uuid>", "kind": "marker", "time": 7056000000},
  {"id": "<uuid>", "kind": "marker", "time": 7408800000}
]}
```

| Field | |
| --- | --- |
| `n` | Counts up by one in each writer's history, so a gap shows that something hasn't synced yet. |
| `at` | When: milliseconds since 1970, then a counter for edits in the same millisecond. It's never earlier than an edit the writer has already seen, even if the computer's clock is wrong. |
| `by` | The person who made it. |
| `label` | What the history and the Undo menu call it. |
| `undoes` | The writer and `n` of the edit this one undoes, if it does. |
| `set` | The things it changes, each with only the fields that change. |

There's no separate way to add or remove. Setting fields on a new `id` adds it, and `"removed": true` removes it, so it can be put back.

**Putting them together.** Edits are applied in order of `at`, then by the writer's name. The last to set a field wins, field by field: if one person renames a marker while another moves it, both happen. The order files arrive in makes no difference.

**The writer** is a new random name whenever the app can't tell that the end of a history is its own, such as after a backup is restored or a project is copied. A new file starts at about 1 MB, as sync services often send a whole file again when it grows.

## What's in a project

Lengths and moments are whole numbers of ticks, 705,600,000 a second, from the start of the song. Colours are `#RRGGBB`. `order` is text that sorts, so something can be put between two others without changing either.

| Kind | Fields |
| --- | --- |
| `project` | `name`, `frameRate` |
| `person` | `name` |
| `list` | `name`, `order` |
| `item` | `list`, `song`, `order`: a song's place in a list. A song can be in several. |
| `song` | `name`, `artist`, `startTimecode` (`01:00:00:00`), `version` (the one in use) |
| `version` | `song`, `name`, `order` |
| `track` | `song`, `name`, `stemType`, `order`, `gain`, `muted`, `solo`, `output` |
| `clip` | `track`, `version`, `media`, `time`: the audio a track plays in one version of the song |
| `media` | `sha256`, `extension`, `name` (as imported), `length`, `sampleRate`, `channels` |
| `stemType` | `name`, `icon`, `colour`, `order` |
| `lane` | `name`, `colour`, `stemType`, `order`: shared by the whole project, so Kick is the same lane in each song |
| `marker` | `song`, `lane`, `time`, `length`, `name`, `number`, `note`, `colour` (the lane's, if left out) |
| `section` | `song`, `time`, `name`, `colour`: lasts until the next |
| `tempo` | `song`, `time`, `bpm`, `ramp` (moves steadily to the next one's), `beats`, `unit` |
| `note` | `song`, `time` (left out for the whole song), `text`, `done` |

## Opening one safely

- A last line that's cut short is left alone until the rest arrives.
- A gap in `n`, or media that isn't there, is shown as missing. Nothing is removed because of it.
- Two copies of a file made by a sync service ("conflicted copy") are both read: the same writer and `n` is the same edit.
- Kinds and fields this version doesn't know are kept, and written back as they were.
- A higher `format` than the app knows opens to look at, not to change.
