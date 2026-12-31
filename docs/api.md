# Remote control

Other programs can read a project, play it and mark it up, on the same Mac or from other computers. It's off until you turn it on in **Markery > Settings**, under **Remote Control**, where you choose how much each of those can do: read only, read and control, or make changes too.

## Over HTTP

Everything is under `http://localhost:8642/api/v1`. What's sent and what comes back is JSON, sent with a `Content-Type` of `application/json`.

```sh
curl localhost:8642/api/v1/track
curl localhost:8642/api/v1/playback -H 'Content-Type: application/json' -d '{"time": 62.5, "playing": true}'
curl localhost:8642/api/v1/markers -H 'Content-Type: application/json' \
  -d '{"track": "Lanterns", "markers": [{"time": 12.4, "lane": "Snare"}, {"timecode": "01:00:14:00", "lane": "Cues", "number": "3"}]}'
```

- **Times** are in seconds from the start of the track. A marker, section or note can be placed by `timecode` instead, which goes by the track's start.
- **Tracks and lanes** go by their id or their name.
- **`project`** can be added to all but `GET /` and `POST /projects`, as an open project's id or name. Without it, it's the project in front.
- **Changes** are one step to undo for each request, however many things are in it. If any of it is wrong, none of it is done.
- **What goes wrong** comes back as `{"error": "..."}` with a status: 400 for something that can't be read, 403 for what isn't allowed, 404 for what isn't there, 409 for what can't be done at the moment.

## From other computers

Choose what they can do under **Other computers can**. The settings show the address to use, such as `http://stage-mac.local:8642/api/v1`. The Mac's IP address works too.

A password is optional. With none, other computers can do whatever you chose. If you set one, you also choose what they can do without it: nothing, read, or read and control. Send the password as a bearer token, or as curl's `-u` does, with any name:

```sh
curl stage-mac.local:8642/api/v1/playback -H 'Content-Type: application/json' -d '{"playing": true}'
curl -u me:password -X POST stage-mac.local:8642/api/v1/undo
```

A 401 means it needs the password, or that it was wrong. `POST /projects` and `POST /import` are only for programs on Markery's own Mac, as the files are there.

## For AI assistants

The same commands are there over the Model Context Protocol, at `http://localhost:8642/mcp`. For Claude Code:

```sh
claude mcp add --transport http markery http://localhost:8642/mcp
```

Only what's allowed in the settings is offered. An assistant sees what it asks for, so what's in your project goes wherever that assistant sends it.

## What there is

<!-- commands -->
| HTTP | MCP tool | What it does | Takes |
| --- | --- | --- | --- |
| `GET /` | `get_app` | What Markery this is, and what other programs may do. |  |
| `GET /project` | `get_project` | A project's lists, tracks and marker lanes. | `project` |
| `GET /track` | `get_track` | A track's stems, sections, tempo, key, notes and lyrics. Its markers are asked for separately. | `track` |
| `GET /markers` | `get_markers` | A track's markers, in order of time. | `track`, `lane`, `from`, `to` |
| `GET /picture` | `get_picture` | A picture of the project's window, as a PNG. |  |
| `GET /playback` | `get_playback` | Whether it's playing, where it is, and the loop. |  |
| `POST /playback` | `set_playback` | Plays, pauses, goes somewhere, or loops part of the track. They can be done together. | `track`, `playing`, `time`, `timecode`, `loopStart`, `loopEnd`, `loop` |
| `GET /outputs` | `get_outputs` | Main's level, where other stems go, and how each pair of outputs is set up. |  |
| `POST /volume` | `set_volume` | Sets Main's level, or mutes it, whatever it's playing on. | `gain`, `db`, `muted` |
| `GET /commands` | `get_commands` | What's in the Markers, View and Playback menus, for run_command. |  |
| `POST /commands` | `run_command` | Does what a menu item does, in the project's window. | `name` |
| `POST /show-mode` | `set_show_mode` | Turns show mode on or off. While it's on nothing in the project can be changed, and it still plays. | `on` |
| `POST /routes` | `set_route` | Sends a type of stem, such as Timecode, to its own outputs instead of Main's. It's for this Mac, and all projects. | `stem`, `device`, `output`, `gain`, `muted`, `remove` |
| `POST /outputs` | `set_output` | Sets up a pair of outputs, on this Mac. What's left out stays as it is. | `output`, `device`, `name`, `gain`, `muted`, `delay`, `alsoPlays`, `eq` |
| `POST /projects` | `open_project` | Opens a project. | `path` |
| `POST /markers` | `add_markers` | Adds markers to a track, as one step to undo. | `track`, `markers` |
| `PATCH /markers` | `change_markers` | Changes markers. What's left out stays as it is. | `markers` |
| `DELETE /markers` | `remove_markers` | Removes markers. | `ids` |
| `GET /curves` | `get_curves` | A track's curves: how far up something is all through it, as points it goes through. | `track`, `lane` |
| `PUT /curves` | `set_curve` | Sets the whole of a curve in a track, as one step to undo. With no points it's cleared. | `track`, `lane`, `points`, `smooth` |
| `POST /stems/{id}/curve` | `follow_stem` | Makes a curve that follows how loud a stem is and how high its notes are. | `id`, `pitch`, `detail`, `lane` |
| `GET /patterns` | `get_patterns` | A track's patterns: the stretches of its cue stacks that repeat, in order of time. | `track` |
| `POST /patterns` | `add_patterns` | Repeats the markers in a stretch of a lane, as far as end. Changing them changes the repeats. | `track`, `patterns` |
| `PATCH /patterns` | `change_patterns` | Changes patterns. What's left out stays as it is. | `patterns` |
| `DELETE /patterns` | `remove_patterns` | Removes patterns, and any that play them again. Their markers stay. | `ids` |
| `POST /sections` | `add_sections` | Adds sections to a track. Each lasts until the next. | `track`, `sections` |
| `PATCH /sections` | `change_sections` | Changes sections. What's left out stays as it is. | `sections` |
| `DELETE /sections` | `remove_sections` | Removes sections. | `ids` |
| `POST /notes` | `add_notes` | Adds notes to a track. One with no time or timecode is about all of it. | `track`, `notes` |
| `PATCH /notes` | `change_notes` | Changes notes. What's left out stays as it is. | `notes` |
| `DELETE /notes` | `remove_notes` | Removes notes. | `ids` |
| `PUT /tempo` | `set_tempo` | Replaces a track's beat grid. The first point is the start of bar 1. | `track`, `points` |
| `PATCH /track` | `change_track` | Changes a track's name, key or the timecode it starts at. | `track`, `name`, `key`, `startTimecode` |
| `PATCH /stems/{id}` | `change_stem` | Changes a stem's name, level, trim, mute or solo. | `id`, `name`, `gain`, `trim`, `muted`, `solo` |
| `POST /stems/{id}/duplicate` | `duplicate_stem` | Adds another stem just like this one, after it. Its markers stay with the first. | `id` |
| `POST /stems/{id}/split` | `split_stem` | Starts splitting a stem into the ones inside it. They're added, muted, when it's done: ask for the track to see how it's getting on. | `id` |
| `POST /lyrics` | `transcribe_lyrics` | Starts writing down what's sung, in place of any lyrics the track has. With text, those words are only timed. Ask for the track to see how it's getting on. | `track`, `text`, `language`, `stems` |
| `POST /lists` | `add_list` | Adds a list to a project, with tracks in it if they're given. | `name`, `tracks` |
| `POST /import` | `import_files` | Imports audio, or folders of it. Files named after instruments in one folder are one track's stems. | `paths`, `track`, `split`, `lyrics`, `normalise` |
| `POST /undo` | `undo` | Undoes the last change made on this Mac. |  |
| `POST /redo` | `redo` | Does what was undone again. |  |
<!-- end -->

## Who can use it

Web pages are never answered. Programs on the same Mac need no password, so any that you run on it can ask. Other computers are only answered if you let them, and with no password that's anyone on the network.

It's plain HTTP, so somebody else on the network could read what's sent, the password included. Use one you don't use elsewhere, and turn it off when it isn't needed.
