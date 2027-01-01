# Contributing

Markery has only just been started, so please open an issue to talk something through before putting time into it.

## How it's put together

- `Packages/MarkeryKit` is nearly all of it, a Swift package:
  - `MarkeryModel` is the project: time, timecode, edits, history, where its media is ([docs/format.md](docs/format.md)), and working out tracks and stems from files' names. It has no screen, sound or network in it.
  - `MarkeryRemote` is the web server that [remote control](docs/api.md) answers from. The commands are in `RemoteCommands.swift`, once for both HTTP and MCP.
  - `MarkeryFormats` is other programs: Reaper, grandMA3 and tables. Each reads or writes a `TrackSheet`, which `MarkeryModel` puts in a project.
  - `MarkeryAnalysis` listens to samples: transients, the tempo and bars, and the key. It opens no files, and is optimised in debug builds too.
  - `MarkeryEngineCore` is the C++ that runs on the audio thread: mixing, loops and LTC.
  - `MarkeryEngine` feeds it: devices, finding and reading files, and the transport.
  - `Markery` is the app: its windows and menus are AppKit, and what's in them SwiftUI. `Document` is an open project and makes all its changes, and `Transport` plays the chosen track. The timeline is AppKit, for its speed: `Viewport` is the part of the track on screen, `TileStore` draws waveforms on other threads, and `LanesView` has the markers.
  - `playback-soak` and `timeline-spike` are tools for measuring playback and drawing on a real Mac.
  - `demo-project` makes a project of made-up music to try things on: `scripts/swift run -c release demo-project "Demo.markery"`. Add `--show` for a recording of a show as well, with a camera, the desk's mix and its timecode.
  - The demo project people download is made by the test `theDemoIsMade`, from stems that aren't in git. Its file is on GitHub as the release `demo-2`, for format 2, and `DemoProject.swift` has its address and SHA-256.
- `App` has the app's `Info.plist` and icon. There's no Xcode project: `scripts/app` builds the package and puts the app together round it.
- `docs/help.md` is the help, in the app and on GitHub. `HelpPage` draws only the Markdown it uses, and a test checks the menus it names. After changing a shortcut, run `WRITE_DOCS=1 scripts/swift test --filter shortcutsAreDocumented`.
- `assets/logo.svg` is the logo. `App/Markery.icon` is the same drawing for the Mac's icon, which adds its own shading: change both.
- `fixtures` has a made-up project in the current format, which changes when the format does.
- `docs/requirements.md` is all it's meant to do, and `docs/roadmap.md` the order it's being built in.

## Checking a change

```sh
scripts/verify                            # everything, its parts side by side
scripts/app                               # builds dist/Markery.app
scripts/dmg                               # that, in a disk image, as releases are
scripts/swift test --filter LTC           # some of the tests
scripts/swift run -c release playback-soak --minutes 1
scripts/swift run -c release timeline-spike --seconds 20
```

`scripts/swift` is `swift`, run in the package, with what the tests need when only the command line tools are installed.

`scripts/app` puts the models that split stems in the app, fetching them (96 MB) the first time. Without the app, `MARKERY_STEMS="$(scripts/stems)"` says where they are. The checks don't need them.

It also builds [whisper.cpp](https://github.com/ggml-org/whisper.cpp) the first time, for finding lyrics, which needs CMake (`brew install cmake`). Without the app, `MARKERY_WHISPER="$(scripts/whisper)"` says where it is. Its model isn't in the app: Markery fetches it when it's asked to.

Markery updates itself with [Sparkle](https://sparkle-project.org). `scripts/appcast` writes the feed that tells it there's a new version, signed with a key that only the releases have. An app you've built has the same version as the last release, so it isn't offered that one.

`playback-soak` plays made-up stems with its output muted, while it blocks the main thread on purpose, and says if anything dropped out. `--device` picks an output by name.

## Ground rules

- Nothing on the audio thread allocates, locks, logs, touches files or calls Swift.
- Never put a real show, or anyone's music, in git or an issue. What tests need is made up, or generated as they run.
- What the app says and the docs are short, in everyday words, with UK spelling.

By contributing, you agree your work is released under the [AGPL-3.0](LICENSE).
