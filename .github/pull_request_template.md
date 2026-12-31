<!-- CONTRIBUTING.md says how Markery is put together and how to check a change. For anything big, please open an issue first. -->

## What this changes

<!-- What it does, and why. If it fixes an issue, say which: Fixes #123 -->

## How it was tested

<!-- What you ran or tried, beyond scripts/verify -->

- [ ] `scripts/verify` passes, with tests for what's changed
- [ ] `docs/help.md` covers anything that looks or works differently
- [ ] A change to the project file changes `docs/format.md` and its fixture too
- [ ] A change to the engine has played through `playback-soak` with nothing dropped
- [ ] Nothing new on the audio thread allocates, locks, logs, touches files or calls Swift
- [ ] No real show or music is in it
