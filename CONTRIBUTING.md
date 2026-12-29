# Contributing

Markery has only just been started, so please open an issue to talk something through before putting time into it.

## How it's put together

- `Packages/MarkeryKit` is nearly all of it, a Swift package:
  - `MarkeryModel` is the project: time, timecode, edits, history, where its media is ([docs/format.md](docs/format.md)), and working out songs and stems from files' names. It has no screen, sound or network in it.
  - `MarkeryEngineCore` is the C++ that runs on the audio thread: mixing, loops and LTC.
  - `MarkeryEngine` feeds it: devices, finding and reading files, and the transport.
  - `playback-soak` and `timeline-spike` are tools for measuring playback and drawing on a real Mac.
- `fixtures` has made-up projects in each version of the format, which have to keep opening.
- `docs/roadmap.md` is what is being built, in order.

## Checking a change

```sh
scripts/verify                            # everything, its parts side by side
scripts/swift test --filter LTC           # some of the tests
scripts/swift run -c release playback-soak --minutes 1
scripts/swift run -c release timeline-spike --seconds 20
```

`scripts/swift` is `swift`, run in the package, with what the tests need when only the command line tools are installed.

`playback-soak` plays made-up stems with its output muted, while it blocks the main thread on purpose, and says if anything dropped out. `--device` picks an output by name.

## Ground rules

- Nothing on the audio thread allocates, locks, logs, touches files or calls Swift.
- Never put a real show, or anyone's music, in git or an issue. What tests need is made up, or generated as they run.
- What the app says and the docs are short, in everyday words, with UK spelling.

By contributing, you agree your work is released under the [AGPL-3.0](LICENSE).
