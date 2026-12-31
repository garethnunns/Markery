# Markery

A Mac app for marking up music for live shows: tracks and stems on a beat grid, marked up, with timecode out and exports to consoles, media servers and edits. Native Swift, open source (AGPL-3.0), public on GitHub. README.md says what it is, CONTRIBUTING.md how it's put together, docs/requirements.md all it's meant to do and what's been decided, docs/roadmap.md the order, .claude/next.md where it has got to, and .claude/LEARNINGS.md what macOS, Core Audio and other programs have surprised us with: add to it whenever they do.

## At the start of a session

Run `/pull` in full before anything else, unless it has already been run this session: whatever was asked for waits until it has said what it found.

## Rules

- Nothing on the audio thread (`mk_render` and what it calls) allocates, locks, logs, touches files or calls Swift. What it shares with other threads is atomic, or goes through the ring.
- Time is a whole number of ticks, 705,600,000 a second (`Ticks`), never a floating point number of seconds, except where another program's format wants one.
- Timecode, in or out, follows a position and a speed, and never assumes a second of song takes a second. Following DJ players later means the speed changes as it plays, stops and goes backwards.
- A project's history is only ever added to, and its media never changed. A change to the file format changes `docs/format.md` and its fixtures with it.
- Something missing or unreadable (a drive gone, a file half synced) is shown as that. It never leads to anything being removed.
- An edit is one undo step, and works out all its changes before making any.
- grandMA3 is reached through MAson (https://github.com/garethnunns/MAson), never a plugin of our own. What Markery needs that MAson can't do is added to MAson, by MAson's own rules, and tried in grandMA3 itself.
- Never send a real show or anyone's music anywhere, or put one in git. Fixtures are made up, or generated as the tests run.
- Colours live in one tokens file only.
- The app is called Markery, with a capital, wherever it's written about. Only addresses and file names are lower case (`markery.app`, `Show.markery`, the repository).
- User-facing text and comments use UK English and single dashes, never double. Tooltips are as simple as they can be: a short sentence in everyday words, and none that only repeats its label. Help is for the rest.
- Writing (the app, docs, release notes, comments, commit messages) avoids "every" and other phrases that have come to sound like AI: "seamless", "effortless", "powerful", "built for", "from day one", "yours to keep", "it's not X, it's Y", slogans, and lists of three for the rhythm of it. Say what the thing does, plainly.
- Don't name other cueing or marker tools in the docs, except as something Markery imports from or exports to.
- A new dependency has to be compatible with the AGPL and earn its place. So does a model: its weights' licence is checked, not only its code's.
- `scripts/verify` passes before a commit. A change to the engine is also played with `scripts/swift run -c release playback-soak --minutes 1`, and for 30 minutes before a release.
- Until 1.0.0 the file format can change, and the only projects are Gareth's: a change to it comes with a script that converts them, run on this Mac with a copy kept of each. Nothing in the app knows of older formats, names or settings: when something changes, it changes everywhere, and what it was goes.
- Work goes on a branch, merged once GitHub's checks pass.
- In the app and its docs, a **track** is one piece of music and its whole timeline, and the files in it are its **stems**. A recording of a whole show is a **show record**. The code and the file format are older than that: there, a track is a `song` and a stem is a `track`.
- Once the app has been installed during a session (`/install`), install it again after each change that follows, as soon as the checks pass, without being asked.
- A release needs `docs/release-notes/<version>.md`.
- Commit messages are short, to the point and witty if possible, with all the detail in the body; one that changes the version has it in its subject (`Fonts all the way down; 0.2.0`). Commit messages never carry a `Co-Authored-By` line, or any other attribution to Claude, and neither do pull requests, their comments or reviews: no "Generated with Claude Code".
- `/commit` commits that way, and pushes. `/patch`, `/minor` and `/major` make a release (`.claude/release.md`), stopping before it is published. `/pull` brings in changes from git. `/install` builds the app and opens it.
